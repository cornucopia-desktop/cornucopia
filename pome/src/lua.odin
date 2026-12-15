// pome's Lua: its shipped pearline.lua, its primitives and its answers to the host's hooks. The
// state itself is the host's. A document is its number, counted from 1 in the order it opened.
package pome

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import lua "vendor:lua/5.4"
import "pear:host"
import "pear:text"
import "links"

PEARLINE :: #load("pearline.lua", string)

@(private = "file")
PRIMITIVES := [?]host.Primitive {
    {"text", "save", text_save},
    {"find", "open", find_open},
    {"documents", "open", documents_open},
    {"documents", "open_at", documents_open_at},
    {"history", "back", history_back},
    {"history", "forward", history_forward},
    {"links", "lit", links_lit},
    {"pane", "next", pane_next_give},
    {"files", "selection", files_selection_give},
    {"links", "at_caret", links_at_caret},
    {"views", "show", views_show},
    {"files", "op", files_op},
}

@(private = "file")
HOOKS :: host.Hooks {
    folder = proc(host: ^host.Host) -> string { return line_folder(pome_from(host)) },
    workspace = proc(host: ^host.Host) -> string { return view_workspace(pome_from(host)) },
    output = proc(host: ^host.Host, line: ^lua.State, value: string) { pane_output(pome_from(host), line, value) },
    line_ended = proc(host: ^host.Host, line: ^lua.State) { pane_line_ended(pome_from(host), line) },
    run_ended = proc(host: ^host.Host) {},
    texts = proc(host: ^host.Host) -> []^text.Text {
        pome := pome_from(host)
        found := make([]^text.Text, pome.document_count, context.temp_allocator)
        for &document, index in pome.documents[:pome.document_count] {
            found[index] = &document
        }
        return found
    },
    shown = proc(host: ^host.Host) -> int {
        pome := pome_from(host)
        switch pome.view {
        case .Editor: return pome.shown + 1
        case .Files: return 0
        case .Terminal:
        }
        return -1
    },
    text_at = document_at,
    edited_at = proc(host: ^host.Host, number: int) -> (edited: []text.Text, ok: bool) {
        document := document_at(host, number) or_return
        return ([^]text.Text)(document)[:1], true
    },
    question_up = proc(host: ^host.Host) -> bool { return false },
    bind_in_scope = proc(app: ^host.Host, bind: host.Bind) -> bool {
        return bind.scope.key == "" || VIEW_NAMES[pome_from(app).view] == bind.scope.word
    },
}

KIND_NAMES := [links.Kind]string {
    .Path  = "path",
    .Place = "place",
    .Url   = "url",
}

lua_start :: proc(pome: ^Pome) {
    pome.name, pome.shipped, pome.hooks = "pome", PEARLINE, HOOKS
    host.lua_start(pome, proc(state: ^lua.State) { host.primitives_global(state, "pome", PRIMITIVES[:]) })
}

pome_from :: proc(host: ^host.Host) -> ^Pome {
    return container_of(host, Pome, "shared")
}

@(private = "file")
pome_of :: proc(state: ^lua.State) -> ^Pome {
    return pome_from(host.host_of(state))
}

// 0 is the files listing, once it is open; documents count from 1.
@(private = "file")
document_at :: proc(host: ^host.Host, number: int) -> (^text.Text, bool) {
    pome := pome_from(host)
    if number == 0 && pome.files.opened {
        return &pome.files.listing, true
    }
    if number < 1 || number > pome.document_count {
        return nil, false
    }
    return &pome.documents[number - 1], true
}

@(private = "file")
document_argument :: proc(state: ^lua.State, pome: ^Pome, position: c.int) -> ^text.Text {
    number := int(lua.L_checkinteger(state, position))
    document, open := document_at(pome, number)
    if !open {
        host.fail(state, fmt.tprintf("no document %d", number))
    }
    return document
}

// (document): writes its file.
@(private = "file")
text_save :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    document := document_argument(state, pome, 1)
    said: string
    saved: bool
    if document == &pome.files.listing {
        said, saved = listing_save(pome)
    } else {
        said, saved = host.text_save(pome, document)
    }
    if !saved {
        return host.fail(state, said)
    }
    return host.give(state, said)
}

// (document): ctrl+f's popup over it, which is shown.
@(private = "file")
find_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    document := document_argument(state, pome, 1)
    if shown, has_text := area_text(pome); !has_text || document != shown {
        return host.fail(state, "a find works on the shown text")
    }
    if host.popup_up(pome) {
        return host.fail(state, "answer the popup first")
    }
    if problem, opened := host.find_open(pome, document, document.id); !opened {
        return host.fail(state, problem)
    }
    return 0
}

// (path): its document shown.
@(private = "file")
documents_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    if problem, opened := document_open(pome, host.text_argument(state, 1)); !opened {
        return host.fail(state, problem)
    }
    return 0
}

// (path, line, column): its document shown, the caret on line and column, counted from 1.
@(private = "file")
documents_open_at :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    line := int(lua.L_checkinteger(state, 2))
    column := int(lua.L_optinteger(state, 3, 1))
    if problem, opened := document_open(pome, host.text_argument(state, 1)); !opened {
        return host.fail(state, problem)
    }
    if pome.view == .Editor {
        text.go_to(document_shown(pome), {line - 1, column - 1})
    }
    return 0
}

// Whether there was a place to go back to; while the command line is typed in, a run.
@(private = "file")
history_back :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    return history_give(state, pome, -1)
}

@(private = "file")
history_forward :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    return history_give(state, pome, 1)
}

// A step back (-1) or forward (1) in whatever has focus: the pane's runs while the command line
// is typed in, else the shown view's places.
@(private = "file")
history_give :: proc(state: ^lua.State, pome: ^Pome, step: int) -> c.int {
    if pome.command_line.typing {
        return host.give(state, pane_step(pome, step))
    }
    switch pome.view {
    case .Editor:
        return host.give(state, step < 0 ? history_step(pome, &pome.back, &pome.forward) : history_step(pome, &pome.forward, &pome.back))
    case .Files:
        files := &pome.files
        from, to := &files.back, &files.forward
        if step > 0 {
            from, to = to, from
        }
        problem, stepped := files_step(pome, from, to)
        if problem != "" {
            return host.fail(state, problem)
        }
        return host.give(state, stepped)
    case .Terminal:
    }
    return host.give(state, false)
}

// (view): editor, files or terminal shown, each as it was left.
@(private = "file")
views_show :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    word := host.text_argument(state, 1)
    for name, view in VIEW_NAMES {
        if name == word {
            if problem := view_show(pome, view); problem != "" {
                return host.fail(state, problem)
            }
            return 0
        }
    }
    return host.fail(state, "editor, files or terminal")
}

// (op): one of the files view's own, while it shows.
@(private = "file")
files_op :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    if pome.view != .Files {
        return host.fail(state, "files is not shown")
    }
    problem := ""
    switch op := host.text_argument(state, 1); op {
    case "up": problem = files_up(pome)
    case "reload": problem = files_reload(pome)
    case "ignored": files_ignored_toggle(pome)
    case "new": files_row_new(pome)
    case "trash": files_trash_toggle(pome)
    case "cd":
        path, on_entry := listing_at_caret(pome)
        if !on_entry {
            problem = "no entry here"
        } else {
            problem = terminal_cd(pome, os.is_dir(path) ? path : filepath.dir(path))
        }
    case "row_up": files_row_step(pome, -1)
    case "row_down": files_row_step(pome, 1)
    case: problem = fmt.tprintf("no files op %s", op)
    }
    if problem != "" {
        return host.fail(state, problem)
    }
    return 0
}

// The lit link's target and kind, else nil; alt+n and alt+p go on from a pane link's row.
@(private = "file")
links_lit :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    link, lit := link_lit(pome)
    if lit {
        pane_followed_from(pome, link)
    }
    return link_give(state, pome, link, lit)
}

// The paths of the entries the listing's selections are on while files is shown, else nil.
@(private = "file")
files_selection_give :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    if pome.view != .Files {
        lua.pushnil(state)
        return 1
    }
    return host.give(state, files_selection(pome))
}

// (step): the target and kind of the shown run's next result that way, else nil.
@(private = "file")
pane_next_give :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    target, kind, ok := pane_next(pome_of(state), int(lua.L_checkinteger(state, 1)))
    if !ok {
        lua.pushnil(state)
        return 1
    }
    host.lua_value_push(state, target)
    host.lua_value_push(state, KIND_NAMES[kind])
    return 2
}

// The target and kind of the link under the caret, else nil.
@(private = "file")
links_at_caret :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pome := pome_of(state)
    if path, on_entry := listing_at_caret(pome); on_entry {
        host.lua_value_push(state, path)
        host.lua_value_push(state, KIND_NAMES[.Path])
        return 2
    }
    link, under := link_at_caret(pome)
    return link_give(state, pome, link, under)
}

@(private = "file")
link_give :: proc(state: ^lua.State, pome: ^Pome, link: ^links.Link, found: bool) -> c.int {
    if !found {
        lua.pushnil(state)
        return 1
    }
    host.lua_value_push(state, pane_target(pome, link))
    host.lua_value_push(state, KIND_NAMES[link.kind])
    return 2
}
