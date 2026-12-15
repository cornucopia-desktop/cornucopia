// A .conf file as top-level pieces: forms to edit, broken pieces as raw text (ws.md decision 16).
package conf

import "core:strings"
import forms "../../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"

Form :: struct {}

Broken :: struct {
    problem: string,
}

// Space and comments between pieces.
Filler :: struct {}

Piece_Kind :: union #no_nil {
    Form,
    Broken,
    Filler,
}

Piece :: struct {
    kind:  Piece_Kind,
    bytes: string,  // as read, written back unless edited
    line:  int,     // its first, in the file
}

Conf :: struct {
    path:   string,
    pieces: [dynamic]Piece,
}

// The cut only finds where pieces end; libforms judges each one. A piece opened by ( ends when its
// depth is back to 0, or at a ( in column 0 while it is open. Anything else runs to its line's end.
// (hole allocator-param :tags (memory pearuser) :sev polish) every caller passes context.temp_allocator; drop the param, allocate in temp.
cut :: proc(path, bytes: string, allocator := context.allocator) -> (pieces: [dynamic]Piece) {
    context.allocator = allocator
    line := 1
    for at := 0; at < len(bytes); {
        start, start_line := at, line
        filler := true
        if bytes[at] == '(' {
            at, line = form_end(bytes, at, line)
            filler = false
        } else if bytes[at] == ';' {
            at = line_end(bytes, at)
        } else if strings.is_space(rune(bytes[at])) {
            line += int(bytes[at] == '\n')
            at += 1
        } else {
            at = line_end(bytes, at)
            filler = false
        }
        if filler {
            filler_extend(&pieces, bytes[start:at], start_line)
        } else {
            append(&pieces, piece_judge(path, bytes[start:at], start_line))
        }
    }
    return
}

// forms when some piece is a form and forms are at least as many as broken pieces.
is_forms :: proc(pieces: []Piece) -> bool {
    form_count, broken_count := 0, 0
    for piece in pieces {
        switch _ in piece.kind {
        case Form:
            form_count += 1
        case Broken:
            broken_count += 1
        case Filler:
        }
    }
    return form_count > 0 && form_count >= broken_count
}

// After the ) that brings depth to 0, else before a ( in column 0, else at the end.
@(private = "file")
form_end :: proc(bytes: string, start, start_line: int) -> (at, line: int) {
    depth := 0
    in_text := false
    line = start_line
    for at = start; at < len(bytes); at += 1 {
        character := bytes[at]
        line += int(character == '\n')
        switch {
        case in_text && character == '\\':
            at += 1
            line += int(at < len(bytes) && bytes[at] == '\n')
        case in_text:
            in_text = character != '"'
        case character == '"':
            in_text = true
        case character == ';':
            at = line_end(bytes, at) - 1
        case character == '(':
            if at > start && bytes[at - 1] == '\n' {
                return at, line
            }
            depth += 1
        case character == ')':
            depth -= 1
            if depth == 0 {
                return at + 1, line
            }
        }
    }
    return len(bytes), line
}

@(private = "file")
line_end :: proc(bytes: string, at: int) -> int {
    end := strings.index_byte(bytes[at:], '\n')
    return end < 0 ? len(bytes) : at + end
}

// Space and comments in a row are one piece.
@(private = "file")
filler_extend :: proc(pieces: ^[dynamic]Piece, bytes: string, line: int) {
    if len(pieces) > 0 {
        last := &pieces[len(pieces) - 1]
        if _, is_filler := last.kind.(Filler); is_filler {
            last.bytes = string(raw_data(last.bytes)[:len(last.bytes) + len(bytes)])
            return
        }
    }
    append(pieces, Piece{kind = Filler{}, bytes = bytes, line = line})
}

@(private = "file")
piece_judge :: proc(path, bytes: string, line: int) -> Piece {
    file := forms.read_text_at(strings.clone_to_cstring(path, context.temp_allocator), strings.clone_to_cstring(bytes, context.temp_allocator), i32(line))
    defer forms.close(file)
    problem := string(forms.problem(file))
    if problem == "" {
        return {kind = Form{}, bytes = bytes, line = line}
    }
    return {kind = Broken{strings.clone(problem)}, bytes = bytes, line = line}
}

// (hole conf-view :tags pearuser :sev gap) designed later (decision 28): a .conf opens in the text view, pieces are not edited as forms.
draw :: proc(app: ^ui.App, conf: ^Conf) {
}
