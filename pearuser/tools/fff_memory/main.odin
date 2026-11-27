// Measures the resident memory fff's index adds for a folder, over synthetic trees, and fits it to
// what a walk of a folder counts: bytes = base + per_file*files + per_folder*folders +
// per_path_byte*path_bytes, the count by fff's rules. It ends with the numbers as finder.odin holds them, and the fff commit
// measured; run it again when fff's pin moves.
// Usage: fff_memory [folder...]   every synthetic case, the fit, then the fit's guess against the
//                                 measure for each folder given
//        fff_memory one <folder>  one index in this process: prints the bytes it added
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import "../../src/fff"

FILE_COUNTS := [?]int{2000, 10000, 40000, 100000}
NAME_LENGTHS := [?]int{8, 40, 120}
FILES_PER_FOLDER := [?]int{20, 500}

main :: proc() {
    if len(os.args) == 3 && os.args[1] == "one" {
        fmt.println(index_measure(os.args[2]))
        return
    }
    scratch, _ := os.make_directory_temp("", "fff-memory-*", context.allocator)
    defer os.remove_all(scratch)
    rows := make([dynamic][4]f64)
    measured := make([dynamic]f64)
    fmt.println("files  folders  path bytes  MB added")
    for files in FILE_COUNTS {
        for length in NAME_LENGTHS {
            for per_folder in FILES_PER_FOLDER {
                folder := filepath.join({scratch, "tree"}, context.allocator) or_else ""
                defer delete(folder)
                tree_make(folder, files, length, per_folder)
                count := walk(folder)
                added := child_measure(folder)
                os.remove_all(folder)
                fmt.printfln("%6d  %7d  %10d  %8.1f", count.files, count.folders, count.path_bytes, added / 1e6)
                append(&rows, row_of(count))
                append(&measured, added)
                free_all(context.temp_allocator)
            }
        }
    }
    fit := least_squares(rows[:], measured[:])
    worst: f64
    for row, index in rows {
        worst = max(worst, abs(guess(fit, row) - measured[index]) / measured[index])
    }
    fmt.printfln("\nworst miss over the cases: %.0f%%", worst * 100)
    for folder in os.args[1:] {
        count := walk(folder)
        fmt.printfln("\n%s: %d files, %d folders, %d path bytes", folder, count.files, count.folders, count.path_bytes)
        fmt.printfln("  guess %.1f MB, measured %.1f MB", guess(fit, row_of(count)) / 1e6, child_measure(folder) / 1e6)
    }
    _, commit, _, _ := os.process_exec({command = {"git", "-C", #directory + "/../../vendor/fff", "rev-parse", "HEAD"}}, context.temp_allocator)
    fmt.printfln("\nFINDER_FFF_COMMIT :: \"%s\"", strings.trim_space(string(commit)))
    fmt.printfln("FINDER_BYTES_BASE :: %.0f", fit[0])
    fmt.printfln("FINDER_BYTES_PER_FILE :: %.1f", fit[1])
    fmt.printfln("FINDER_BYTES_PER_FOLDER :: %.1f", fit[2])
    fmt.printfln("FINDER_BYTES_PER_PATH_BYTE :: %.2f", fit[3])
}

// files empty files under folders of per_folder each, every file name length bytes long.
tree_make :: proc(folder: string, files, length, per_folder: int) {
    os.make_directory(folder)
    padding := strings.repeat("n", max(length - 8, 0))
    defer delete(padding)
    for index in 0 ..< files {
        sub := fmt.tprintf("%s/d%05d", folder, index / per_folder)
        if index % per_folder == 0 {
            os.make_directory(sub)
        }
        name := fmt.tprintf("%s%08d", padding, index)[:max(length, 8)]
        file, _ := os.create(fmt.tprintf("%s/%s", sub, name))
        os.close(file)
        if index % 1000 == 999 {
            free_all(context.temp_allocator)
        }
    }
}

// Counted by fff's rules, as pearuser counts a folder before it indexes it.
walk :: proc(folder: string) -> fff.Count {
    count, _ := fff.count(folder, {}, math.F64_MAX)
    return count
}

// Runs `one` in a fresh process, so what earlier indexes left in this one does not count.
child_measure :: proc(folder: string) -> f64 {
    _, output, _, problem := os.process_exec({command = {os.args[0], "one", folder}}, context.temp_allocator)
    if problem != nil {
        return 0
    }
    bytes, _ := strconv.parse_f64(strings.trim_space(string(output)))
    return bytes
}

// Waits for the scan, and a second more for what follows it.
index_measure :: proc(folder: string) -> int {
    frecency, _ := os.make_directory_temp("", "fff-memory-frecency-*", context.allocator)
    defer os.remove_all(frecency)
    before := memory_resident()
    finder, _, _ := fff.open(folder, frecency)
    time.sleep(200 * time.Millisecond)
    for fff.scanning(finder) {
        time.sleep(50 * time.Millisecond)
    }
    time.sleep(time.Second)
    added := memory_resident() - before
    fff.close(finder)
    return added
}

// VmRSS from /proc/self/status, in bytes.
memory_resident :: proc() -> int {
    status, _ := os.read_entire_file("/proc/self/status", context.temp_allocator)
    for line in strings.split_lines(string(status), context.temp_allocator) {
        if strings.has_prefix(line, "VmRSS:") {
            kilobytes, _ := strconv.parse_int(strings.trim_suffix(strings.trim_space(line[len("VmRSS:"):]), " kB"))
            return kilobytes * 1024
        }
    }
    return 0
}

row_of :: proc(count: fff.Count) -> [4]f64 {
    return {1, f64(count.files), f64(count.folders), f64(count.path_bytes)}
}

guess :: proc(fit: [4]f64, row: [4]f64) -> f64 {
    return fit[0] * row[0] + fit[1] * row[1] + fit[2] * row[2] + fit[3] * row[3]
}

// The fit that leaves the least squared miss: the normal equations, by Gaussian elimination.
least_squares :: proc(rows: [][4]f64, measured: []f64) -> (fit: [4]f64) {
    system: [4][5]f64
    for row, index in rows {
        for line in 0 ..< 4 {
            for column in 0 ..< 4 {
                system[line][column] += row[line] * row[column]
            }
            system[line][4] += row[line] * measured[index]
        }
    }
    for pivot in 0 ..< 4 {
        for line in pivot + 1 ..< 4 {
            factor := system[line][pivot] / system[pivot][pivot]
            for column in pivot ..< 5 {
                system[line][column] -= factor * system[pivot][column]
            }
        }
    }
    for line := 3; line >= 0; line -= 1 {
        total := system[line][4]
        for column in line + 1 ..< 4 {
            total -= system[line][column] * fit[column]
        }
        fit[line] = total / system[line][line]
    }
    return
}
