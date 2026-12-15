// The command line's history: the lines run, oldest first, one to a line in a file under
// XDG_STATE_HOME. Anything may have written the file, so its read is capped and each line checked.
package history

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"

LINES :: 1000
LINE_BYTES :: 1023  // what the command line's field holds
FILE_BYTES :: LINES * (LINE_BYTES + 1)

// XDG_STATE_HOME/APP/history, else ~/.local/state/APP/history. Temp-allocated.
path :: proc(app: string) -> (path: string, found: bool) {
    return ui.path_expand(fmt.tprintf("~/.local/state/%s/history", app))
}

// The file's lines that add keeps, from its last FILE_BYTES only. No file is no lines; a path that
// is not a regular file is refused.
read :: proc(path: string) -> (lines: [dynamic]string, problem: os.Error) {
    bytes, cut, read_problem := tail_read(path)
    if read_problem == .Not_Exist {
        return lines, nil
    }
    if read_problem != nil {
        return lines, read_problem
    }
    text := string(bytes)
    if cut {
        newline := strings.index_byte(text, '\n')
        text = newline < 0 ? "" : text[newline + 1:]  // the first line was cut
    }
    for line in strings.split_lines_iterator(&text) {
        add(&lines, line)
    }
    return lines, nil
}

// line as the newest, once: an older copy of it goes, and past LINES the oldest. A line that is
// empty, longer than the field holds, bad UTF-8 or with a control character is not kept.
add :: proc(lines: ^[dynamic]string, line: string) {
    if !keepable(line) {
        return
    }
    if index, found := slice.linear_search(lines[:], line); found {
        delete(lines[index])
        ordered_remove(lines, index)
    }
    if len(lines) == LINES {
        delete(lines[0])
        ordered_remove(lines, 0)
    }
    append(lines, strings.clone(line))
}

// line at the file's end, so runs that share the file keep each other's lines; read keeps a
// repeat once. Past twice FILE_BYTES the file is written again with only what read keeps.
append_line :: proc(path, line: string) -> os.Error {
    if !keepable(line) {
        return nil
    }
    file := os.open(path, {.Write, .Append, .Create}, os.perm(0o600)) or_return
    _, problem := os.write_string(file, strings.concatenate({line, "\n"}, context.temp_allocator))
    size, _ := os.file_size(file)
    os.close(file)
    if problem != nil || size <= 2 * FILE_BYTES {
        return problem
    }
    lines := read(path) or_return
    defer {
        for kept in lines {
            delete(kept)
        }
        delete(lines)
    }
    return ui.file_replace_with_string(path, text(lines[:]))
}

// The file's text: a line each, oldest first. Temp-allocated.
text :: proc(lines: []string) -> string {
    builder := strings.builder_make(context.temp_allocator)
    for line in lines {
        strings.write_string(&builder, line)
        strings.write_byte(&builder, '\n')
    }
    return strings.to_string(builder)
}

// The file's last FILE_BYTES at most, and whether more was before them. Opened without blocking,
// so a fifo is refused rather than waited on. Temp-allocated.
@(private = "file")
tail_read :: proc(path: string) -> (bytes: []u8, cut: bool, problem: os.Error) {
    file := os.open(path, {.Read, .Non_Blocking}) or_return
    defer os.close(file)
    info := os.fstat(file, context.temp_allocator) or_return
    if info.type != .Regular {
        return nil, false, .Invalid_File
    }
    size := os.file_size(file) or_return
    start := max(size - FILE_BYTES, 0)
    os.seek(file, start, .Start) or_return
    bytes = make([]u8, size - start, context.temp_allocator)
    count := os.read_full(file, bytes) or_return
    return bytes[:count], start > 0, nil
}

@(private = "file")
keepable :: proc(line: string) -> bool {
    if line == "" || len(line) > LINE_BYTES || !utf8.valid_string(line) {
        return false
    }
    for character in line {
        if character < 0x20 || character == 0x7f {
            return false
        }
    }
    return true
}
