// Candidates for a field as it is typed: a dropdown below it or a dropup above it, the best match
// nearest the field. Up and down move; tab puts the one under the cursor in, and so does enter
// once up or down moved it, which then submits the field. Left and right are the field's.
package pearuser

import "core:os"
import "core:slice"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import "fff"

COMPLETION_ROWS :: 10
COMPLETION_MATCHES :: 200

Candidate :: struct {
    text: string,
    kind: Candidate_Kind,
}

Candidate_Kind :: enum {
    File,
    Folder,
    Name,  // a place's or a source's
}

// Where the candidates came from, so they are made again only when it changes.
Completion_Source :: union {
    Completed_Folder,
    Completed_Names,
}

Completed_Folder :: struct {
    folder: string,
    hidden: bool,  // its hidden entries are in
}

Completed_Names :: enum {
    Sources,
    Places,
}

Completion_Side :: enum {
    Below,
    Above,
}

Completion :: struct {
    candidates: [dynamic]Candidate,
    shown:      [dynamic]int,  // into candidates, best first
    query:      Maybe(string),  // what shown matches
    source:     Completion_Source,
    side:       Completion_Side,
    moved:      bool,  // up or down moved the cursor since the last match
    list:       ui.List,
}

// The entries of folder, read again only when it or hidden changes; hidden ones only if hidden.
completion_fill_folder :: proc(completion: ^Completion, folder: string, hidden: bool) {
    if held, filled := completion.source.(Completed_Folder); filled && held.folder == folder && held.hidden == hidden {
        return
    }
    completion_clear(completion)
    completion.source = Completed_Folder{strings.clone(folder), hidden}
    entries, problem := os.read_all_directory_by_path(folder, context.temp_allocator)
    if problem != nil {
        return
    }
    slice.sort_by(entries, proc(first, second: os.File_Info) -> bool {
        return first.name < second.name
    })
    for entry in entries {
        if hidden || !strings.has_prefix(entry.name, ".") {
            is_folder := entry.type == .Directory || os.is_dir(entry.fullpath)
            append(&completion.candidates, Candidate{strings.clone(entry.name), is_folder ? .Folder : .File})
        }
    }
}

// The source names, or the place names.
completion_fill_names :: proc(completion: ^Completion, names: Completed_Names) {
    if held, filled := completion.source.(Completed_Names); filled && held == names {
        return
    }
    completion_clear(completion)
    completion.source = names
    switch names {
    case .Sources:
        for source in SOURCES {
            append(&completion.candidates, Candidate{strings.clone(source.name), .Name})
        }
        for source in PICK_SOURCES {
            append(&completion.candidates, Candidate{strings.clone(source), .Name})
        }
    case .Places:
        for sink in SINKS {
            append(&completion.candidates, Candidate{strings.clone(sink.name), .Name})
        }
    }
}

completion_clear :: proc(completion: ^Completion) {
    for candidate in completion.candidates {
        delete(candidate.text)
    }
    clear(&completion.candidates)
    clear(&completion.shown)
    if query, matched := completion.query.?; matched {
        delete(query)
    }
    completion.query = nil
    if held, filled := completion.source.(Completed_Folder); filled {
        delete(held.folder)
    }
    completion.source = nil
}

// The list beside field while any candidate matches query. accepted is the one tab or right put in.
completion_draw :: proc(pearuser: ^Pearuser, completion: ^Completion, field: mu.Rect, side: Completion_Side, query: string) -> (accepted: Candidate, chosen: bool) {
    completion.side = side
    if matched, done := completion.query.?; !done || matched != query {
        completion_match(pearuser, completion, query)
    }
    count := len(completion.shown)
    if count == 0 {
        return
    }
    rows := i32(min(count, COMPLETION_ROWS))
    rect := mu.Rect{field.x, field.y + 1, field.w, rows}
    if side == .Above {
        rect.y = field.y - rows
    }
    presses := ui.navigation_presses(pearuser)
    step := presses[.DOWN] - presses[.UP]
    ui.navigation_take(pearuser, .DOWN)
    ui.navigation_take(pearuser, .UP)
    completion.list.cursor = clamp(completion.list.cursor + step, 0, count - 1)
    completion.moved ||= step != 0
    ui.list_follow(&completion.list, int(rows))
    ui.overlay_begin(pearuser, "completion", rect, side == .Above ? .Above : .Below)
    mu.layout_row(pearuser.ctx, {-1}, rows)
    clicked := .SUBMIT in ui.list(pearuser, &completion.list, count, completion, completion_row)
    ui.overlay_end(pearuser)
    entered := completion.moved && presses[.ENTER] > 0
    if !clicked && !entered && presses[.TAB] == 0 {
        return
    }
    ui.navigation_take(pearuser, .TAB)  // enter stays, for the field to submit
    return completion.candidates[completion_shown_at(completion, completion.list.cursor)], true
}

// Best first by fff's matcher, then folders first if (complete :folders-first), unless the query
// has a period (.): that names a file. An empty query keeps the candidates' own order.
@(private = "file")
completion_match :: proc(pearuser: ^Pearuser, completion: ^Completion, query: string) {
    clear(&completion.shown)
    if query == "" {
        for index in 0 ..< len(completion.candidates) {
            append(&completion.shown, index)
        }
    } else {
        texts := make([]string, len(completion.candidates), context.temp_allocator)
        for candidate, index in completion.candidates {
            texts[index] = candidate.text
        }
        append(&completion.shown, ..fff.fuzzy(query, texts, COMPLETION_MATCHES))
    }
    if pearuser.configuration.folders_first && !strings.contains(query, ".") {
        folders := make([dynamic]int, context.temp_allocator)
        files := make([dynamic]int, context.temp_allocator)
        for index in completion.shown {
            append(completion.candidates[index].kind == .Folder ? &folders : &files, index)
        }
        clear(&completion.shown)
        append(&completion.shown, ..folders[:])
        append(&completion.shown, ..files[:])
    }
    if query_before, done := completion.query.?; done {
        delete(query_before)
    }
    completion.query = strings.clone(query)
    completion.moved = false
    completion.list.cursor = completion.side == .Above ? max(len(completion.shown) - 1, 0) : 0
    completion.list.scroll = completion.side == .Above ? max(len(completion.shown) - COMPLETION_ROWS, 0) * 8 : 0
}

// A row of the list: the best is row 0 below a field, and the bottom row above one.
@(private = "file")
completion_shown_at :: proc(completion: ^Completion, row: int) -> int {
    if completion.side == .Above {
        return completion.shown[len(completion.shown) - 1 - row]
    }
    return completion.shown[row]
}

@(private = "file")
completion_row :: proc(app: ^ui.App, completion: ^Completion, row: int) -> ui.Item {
    candidate := completion.candidates[completion_shown_at(completion, row)]
    switch candidate.kind {
    case .Folder:
        return {ui.Icon_Name("folder"), candidate.text}
    case .File:
        return {ui.Icon_File_Name(candidate.text), candidate.text}
    case .Name:
    }
    return {nil, candidate.text}
}

// What a candidate puts in place of the word it completes: a folder ends in a slash (/), so its
// own entries come next; a name ends in a space.
completion_text :: proc(candidate: Candidate) -> string {
    switch candidate.kind {
    case .Folder:
        return strings.concatenate({candidate.text, "/"}, context.temp_allocator)
    case .Name:
        return strings.concatenate({candidate.text, " "}, context.temp_allocator)
    case .File:
    }
    return candidate.text
}
