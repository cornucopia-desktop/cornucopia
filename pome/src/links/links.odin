// The links among drawn rows: paths, path:line:col and URLs. A frame scans each row it draws into
// a fixed list; nearest finds the one an alt+arrow lights.
package links

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// (hole pome-links-cap :tags pome :sev gap) LINKS_MAX is fixed at 256 per frame, silently dropping links near the bottom of dense screens such as files or grep output.
LINKS_MAX :: 256  // past it, a frame's links are dropped
TARGET_BYTES :: 512  // a longer link is not one

Kind :: enum {
    Path,
    Place,  // path:line or path:line:col
    Url,
}

Cell :: struct {
    row, cell: int,
}

Link :: struct {
    kind:   Kind,
    at:     Cell,  // its first drawn cell
    cells:  int,  // how many it covers
    target: [TARGET_BYTES]u8,
    length: int,
}

Found :: struct {
    links: [LINKS_MAX]Link,
    count: int,
}

Direction :: enum {
    Left,
    Right,
    Up,
    Down,
}

clear :: proc(found: ^Found) {
    found.count = 0
}

target :: proc(link: ^Link) -> string {
    return string(link.target[:link.length])
}

// The links in one drawn row. starts is each rune's cell, then the cell past the last; the row is
// drawn from cell left.
scan :: proc(found: ^Found, row: int, runes: []rune, starts: []int, left: int) {
    column := 0
    for column < len(runes) {
        if !word_rune(runes[column]) {
            column += 1
            continue
        }
        end := column
        for end < len(runes) && word_rune(runes[end]) {
            end += 1
        }
        add(found, row, runes[column:end], starts[column] - left, starts[end] - left)
        column = end
    }
}

// The link under cell, if any.
under :: proc(found: ^Found, at: Cell) -> (index: int, ok: bool) {
    for &link, candidate in found.links[:found.count] {
        if link.at.row == at.row && at.cell >= link.at.cell && at.cell < link.at.cell + link.cells {
            return candidate, true
        }
    }
    return
}

// The link nearest from in direction among rows (first, then past the last), never the one
// under from. A row counts as two cells, as a cell is half as wide as it is tall; a step aside
// counts twice a step ahead.
nearest :: proc(found: ^Found, from: Cell, direction: Direction, rows: [2]int) -> (index: int, ok: bool) {
    best := max(int)
    for &link, candidate in found.links[:found.count] {
        if link.at.row < rows[0] || link.at.row >= rows[1] {
            continue
        }
        across := link.at.cell - from.cell
        down := (link.at.row - from.row) * 2
        ahead, aside: int
        switch direction {
        case .Right: ahead, aside = across, down
        case .Left:  ahead, aside = -across, down
        case .Down:  ahead, aside = down, across
        case .Up:    ahead, aside = -down, across
        }
        if ahead <= 0 || link.at.row == from.row && from.cell >= link.at.cell && from.cell < link.at.cell + link.cells {
            continue
        }
        if score := ahead + 2 * abs(aside); score < best {
            best, index, ok = score, candidate, true
        }
    }
    return
}

// The leftmost link on the nearest row up or down from row, among rows: the first alt+up or
// alt+down from nothing lit.
leftmost :: proc(found: ^Found, row: int, direction: Direction, rows: [2]int) -> (index: int, ok: bool) {
    best: [2]int
    for &link, candidate in found.links[:found.count] {
        at := link.at
        if at.row < rows[0] || at.row >= rows[1] || (direction == .Down ? at.row <= row : at.row >= row) {
            continue
        }
        key := [2]int{abs(at.row - row), at.cell}  // smaller is nearer: rows away, then cells
        if !ok || key[0] < best[0] || key[0] == best[0] && key[1] < best[1] {
            best, index, ok = key, candidate, true
        }
    }
    return
}

// A word is a link when it is a URL, has a slash, or ends in :LINE after a name with a dot. A
// word that starts with such a place ends there, as grep -n's and compilers' rows do. Trailing
// punctuation is not part of it. first and past are its drawn cells.
@(private = "file")
add :: proc(found: ^Found, row: int, word: []rune, first, past: int) {
    word := word
    past := past
    if cut := place_prefix(word); cut > 0 {
        past -= len(word) - cut
        word = word[:cut]
    }
    for len(word) > 0 && strings.index_rune(".,;:!?", word[len(word) - 1]) >= 0 {
        word = word[:len(word) - 1]
        past -= 1
    }
    text := utf8.runes_to_string(word, context.temp_allocator)
    name := text[:len(text) - place_suffix(text)]
    kind: Kind
    switch {
    case strings.has_prefix(text, "http://") || strings.has_prefix(text, "https://"):
        kind = .Url
    case name != text && strings.contains_any(name, "./"):
        kind = .Place
    // (hole pome-links-false-positives :tags pome :sev polish) any word containing / is lit as a path link (ratios, MIME types, yes/no in prose and comments), without checking whether the path exists or looks like one.
    case strings.contains_rune(text, '/'):
        kind = .Path
    case:
        return
    }
    if found.count == LINKS_MAX || len(text) > TARGET_BYTES || past <= 0 {
        return
    }
    link := &found.links[found.count]
    shown := max(first, 0)  // scrolled partly off the left
    link.kind, link.at, link.cells = kind, {row, shown}, past - shown
    link.length = copy(link.target[:], text)
    found.count += 1
}

// The runes of the NAME:LINE or NAME:LINE:COL word starts with, when more follows it; else 0.
@(private = "file")
place_prefix :: proc(word: []rune) -> int {
    colon, has_colon := slice.linear_search(word, ':')
    if !has_colon {
        return 0
    }
    end := colon
    for _ in 0 ..< 2 {
        digits_end := end + 1
        for digits_end < len(word) && word[digits_end] >= '0' && word[digits_end] <= '9' {
            digits_end += 1
        }
        if digits_end == end + 1 {
            break
        }
        end = digits_end
        if end == len(word) || word[end] != ':' {
            break
        }
    }
    return end == colon || end == len(word) ? 0 : end
}

// The length of a trailing :LINE or :LINE:COL, else 0.
@(private = "file")
place_suffix :: proc(text: string) -> int {
    rest := text
    numbers := 0
    for numbers < 2 {
        colon := strings.last_index_byte(rest, ':')
        if colon < 0 || colon == len(rest) - 1 || !digits(rest[colon + 1:]) {
            break
        }
        rest = rest[:colon]
        numbers += 1
    }
    return numbers > 0 && len(rest) > 0 ? len(text) - len(rest) : 0
}

@(private = "file")
digits :: proc(text: string) -> bool {
    for character in text {
        if character < '0' || character > '9' {
            return false
        }
    }
    return true
}

// What a link can hold: anything but blanks, quotes and brackets.
@(private = "file")
word_rune :: proc(character: rune) -> bool {
    return character > ' ' && strings.index_rune("\"'`<>()[]{}|", character) < 0
}
