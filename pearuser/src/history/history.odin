// The command line's history: the lines run, oldest first, one to a line in a file under
// XDG_STATE_HOME. Anything may have written the file, so its read is capped and each line checked.
package history

import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

LINES :: 1000
LINE_BYTES :: 1023  // what the command line's field holds
FILE_BYTES :: LINES * (LINE_BYTES + 1)

// XDG_STATE_HOME/pearuser/history, else ~/.local/state/pearuser/history. Temp-allocated.
path :: proc() -> (path: string, found: bool) {
    state_home := os.get_env("XDG_STATE_HOME", context.temp_allocator)
    if !strings.has_prefix(state_home, "/") {
        home := os.get_env("HOME", context.temp_allocator)
        if !strings.has_prefix(home, "/") {
            return "", false
        }
        state_home = strings.concatenate({home, "/.local/state"}, context.temp_allocator)
    }
    return strings.concatenate({state_home, "/pearuser/history"}, context.temp_allocator), true
}

// The file's lines that add keeps, from its last FILE_BYTES only. No file is no lines; a path that
// is not a regular file is refused.
read :: proc(path: string, allocator := context.allocator) -> (lines: [dynamic]string, problem: os.Error) {
    lines = make([dynamic]string, allocator)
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
        delete(lines[index], lines.allocator)
        ordered_remove(lines, index)
    }
    if len(lines) == LINES {
        delete(lines[0], lines.allocator)
        ordered_remove(lines, 0)
    }
    append(lines, strings.clone(line, lines.allocator))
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

destroy :: proc(lines: ^[dynamic]string) {
    for line in lines^ {
        delete(line, lines.allocator)
    }
    delete(lines^)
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
