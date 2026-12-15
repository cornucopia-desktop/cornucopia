// Candidates for a field as it is typed, in a grid: a dropdown below it or a dropup above it, the
// best match nearest the field. The arrows and the mouse move its cursor, as ui.Grid says. Enter
// or a click puts the cursor's candidate in the field to type on from; tab does too, or puts the
// best one in while the cursor is on the field. Enter on the field submits it.
package pearuser

import "core:os"
import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "fff"

COMPLETION_ROWS :: 10
COMPLETION_MATCHES :: 200

Candidate :: struct {
    text, description: string,
    kind:              Candidate_Kind,
}

Candidate_Kind :: enum {
    File,
    Folder,
    Name,  // an op's or a shorthand's
    Program,  // on PATH
    History,  // a line run before, put back whole
}

// Where the candidates came from, so they are made again only when it changes.
Completion_Source :: union {
    Completed_Folder,
    Completed_Names,
    Completed_History,
}

Completed_Folder :: struct {
    // (hole path-fixed) folder cloned per fill; a Path.
    folder: string,
    hidden: bool,  // its hidden entries are in
}

Completed_Names :: enum {
    Ops_And_Programs,
    Shorthands,  // each with its %
}

// The command line's history, newest first.
Completed_History :: struct {}

// The field's text, kept + query, that the shown candidates match.
// (hole query-fixed) kept and query cloned per match, both cut from the 1024-byte Field; Field-sized buffers.
Matched :: struct {
    kept, query: string,
}

Completion :: struct {
    candidates:   [dynamic]Candidate,
    shown:        [dynamic]int,  // into candidates, best first
    matched:      Maybe(Matched),
    source:       Completion_Source,
    name_width:   int,  // the widest shown candidate's text, which its description follows
    column_width: int,  // the widest shown candidate, and a column of space
    drawn_width:  int,  // a column's at the last draw: column_width held to the field's
    grid:         ui.Grid,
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
            append(&completion.candidates, Candidate{text = strings.clone(entry.name), kind = is_folder ? .Folder : .File})
        }
    }
}

// The ops and the programs on PATH, or the shorthands, each with its description: a program's is
// its folder. A program named as an op, or after one of its name earlier on PATH, is left out:
// the op or the earlier one runs.
// (hole op-name-matches :tags pearuser :sev gap) no test types what people reach for (def, refs, rename, fmt) and checks fff ranks the op they mean first.
// (hole op-name-ranking :tags pearuser :sev polish :needs (op-name-matches)) an op the test finds ranked low has neither its name nor fff's scoring changed to put it first.
completion_fill_names :: proc(pearuser: ^Pearuser, completion: ^Completion, names: Completed_Names) {
    if held, filled := completion.source.(Completed_Names); filled && held == names {
        return
    }
    completion_clear(completion)
    completion.source = names
    switch names {
    case .Ops_And_Programs:
        named := make(map[string]bool, context.temp_allocator)
        for op in lua_ops(pearuser) {
            append(&completion.candidates, Candidate{strings.clone(op.name), strings.clone(op.description), .Name})
            named[op.name] = true
        }
        for folder in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
            for program in programs_in(folder) {
                if !named[program] {
                    append(&completion.candidates, Candidate{strings.clone(program), strings.clone(folder), .Program})
                    named[program] = true
                }
            }
        }
    case .Shorthands:
        for shorthand in lua_shorthands(pearuser) {
            append(&completion.candidates, Candidate{strings.concatenate({"%", shorthand.name}), strings.clone(shorthand.description), .Name})
        }
    }
}

// The lines run before, newest first. They change only on a run, which closes the field and so
// clears these.
completion_fill_history :: proc(completion: ^Completion, lines: []string) {
    if _, filled := completion.source.(Completed_History); filled {
        return
    }
    completion_clear(completion)
    completion.source = Completed_History{}
    #reverse for line in lines {
        append(&completion.candidates, Candidate{text = strings.clone(line), kind = .History})
    }
}

// The names of folder's files anyone may run, a link's by what it points to. Temp-allocated.
@(private = "file")
programs_in :: proc(folder: string) -> []string {
    entries, problem := os.read_all_directory_by_path(folder, context.temp_allocator)
    if problem != nil {
        return nil
    }
    programs := make([dynamic]string, context.temp_allocator)
    for entry in entries {
        info := entry
        if entry.type == .Symlink {
            info = os.stat(entry.fullpath, context.temp_allocator) or_continue
        }
        if info.type == .Regular && .Execute_Other in info.mode {
            append(&programs, entry.name)
        }
    }
    return programs[:]
}

completion_clear :: proc(completion: ^Completion) {
    for candidate in completion.candidates {
        delete(candidate.text)
        delete(candidate.description)
    }
    clear(&completion.candidates)
    clear(&completion.shown)
    completion_forget_match(completion)
    if held, filled := completion.source.(Completed_Folder); filled {
        delete(held.folder)
    }
    completion.source = nil
}

// The grid beside field while any candidate matches query; text is the field's, kept + query.
completion_draw :: proc(pearuser: ^Pearuser, completion: ^Completion, field: ^Field, rect: mu.Rect, side: ui.Side, kept, query: string) {
    if matched, is_matched := completion.matched.?; !is_matched || matched != {kept, query} {
        completion_match(pearuser, completion, kept, query)
    }
    count := len(completion.shown)
    if count == 0 {
        return
    }
    if ui.navigation_presses(pearuser)[.TAB] > 0 {
        ui.navigation_take(pearuser, .TAB)
        completion_accept(pearuser, completion, field)
        return
    }
    column_width := min(completion.column_width, int(rect.w))
    if _, is_history := completion.source.(Completed_History); is_history {
        column_width = int(rect.w)  // a line to a row
    }
    completion.drawn_width = column_width
    columns := ui.grid_columns(int(rect.w), column_width)
    rows := min((count + columns - 1) / columns, COMPLETION_ROWS)
    box := mu.Rect{rect.x, rect.y + 1, rect.w, i32(rows)}
    if side == .Above {
        box.y = rect.y - i32(rows)
    }
    completion.grid.side = side
    ui.overlay_begin(pearuser, "completion", box, side)
    mu.layout_row(pearuser.ctx, {-1}, i32(rows))
    taken := .SUBMIT in ui.grid(pearuser, &completion.grid, count, column_width, completion, completion_item)
    ui.overlay_end(pearuser)
    if taken {
        completion_accept(pearuser, completion, field)
    }
}

// Best first by fff's matcher, then folders first if (complete :folders-first), unless the query
// has a period (.): that names a file; ops first if (complete :ops-first). An empty query keeps
// the candidates' own order.
@(private = "file")
completion_match :: proc(pearuser: ^Pearuser, completion: ^Completion, kept, query: string) {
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
        kind_first(completion, .Folder)
    }
    if pearuser.configuration.ops_first {
        kind_first(completion, .Name)
    }
    completion_forget_match(completion)
    completion.matched = Matched{strings.clone(kept), strings.clone(query)}
    completion.name_width, completion.column_width = 0, 0
    for index in completion.shown {
        completion.name_width = max(completion.name_width, int(ui.text_width(nil, completion.candidates[index].text)))
    }
    for index in completion.shown {
        candidate := completion.candidates[index]
        width := int(ui.text_width(nil, completion_label(completion, candidate)))
        if candidate.kind == .File || candidate.kind == .Folder {
            width += ui.ICON_COLUMNS + 1
        }
        completion.column_width = max(completion.column_width, width + 1)
    }
    completion.grid = {}
}

// The shown candidates of kind before the rest, each part kept in its order.
@(private = "file")
kind_first :: proc(completion: ^Completion, kind: Candidate_Kind) {
    first := make([dynamic]int, context.temp_allocator)
    rest := make([dynamic]int, context.temp_allocator)
    for index in completion.shown {
        append(completion.candidates[index].kind == kind ? &first : &rest, index)
    }
    clear(&completion.shown)
    append(&completion.shown, ..first[:])
    append(&completion.shown, ..rest[:])
}

// The candidate under the cursor, else the best, put in the field to type on from. The next tick
// matches again, so a folder's own entries come next.
@(private = "file")
completion_accept :: proc(pearuser: ^Pearuser, completion: ^Completion, field: ^Field) {
    matched := completion.matched.?
    cursor := completion.grid.cursor.? or_else 0
    candidate := completion.candidates[completion.shown[cursor]]
    field_set(pearuser, field, strings.concatenate({matched.kept, completion_text(candidate)}, context.temp_allocator))
    completion_forget_match(completion)
    ui.wake()
}

@(private = "file")
completion_forget_match :: proc(completion: ^Completion) {
    if matched, is_matched := completion.matched.?; is_matched {
        delete(matched.kept)
        delete(matched.query)
    }
    completion.matched = nil
}

@(private = "file")
completion_item :: proc(app: ^ui.App, completion: ^Completion, index: int) -> ui.Item {
    candidate := completion.candidates[completion.shown[index]]
    switch candidate.kind {
    case .Folder:
        return {icon = ui.Icon_Name("folder"), label = candidate.text}
    case .File:
        return {icon = ui.Icon_File_Name(candidate.text), label = candidate.text}
    case .History:
        return {label = ui.label_around(candidate.text, 0, 0, completion.drawn_width - 1)}
    case .Name, .Program:
    }
    return {label = ui.label_around(completion_label(completion, candidate), 0, len(candidate.text), completion.drawn_width - 1)}  // the name kept, the description cut
}

// A name, then its description in a column of its own. Temp-allocated.
@(private = "file")
completion_label :: proc(completion: ^Completion, candidate: Candidate) -> string {
    if candidate.description == "" {
        return candidate.text
    }
    padding := completion.name_width - int(ui.text_width(nil, candidate.text)) + 2
    return strings.concatenate({candidate.text, strings.repeat(" ", padding, context.temp_allocator), candidate.description}, context.temp_allocator)
}

// What a candidate puts in place of the word it completes: a folder ends in a slash (/), so its
// own entries come next; a name ends in a space.
completion_text :: proc(candidate: Candidate) -> string {
    switch candidate.kind {
    case .Folder:
        return strings.concatenate({candidate.text, "/"}, context.temp_allocator)
    case .Name, .Program:
        return strings.concatenate({candidate.text, " "}, context.temp_allocator)
    case .File, .History:
    }
    return candidate.text
}
