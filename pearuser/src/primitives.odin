// The Lua table pearuser: primitives into pearuser's state, each doing one thing and choosing
// nothing; the ops in pearline.lua hold the choices. A tab is its number, counted from 1 in the order tabs were opened; the workspace terminal is 0.
// A problem is a Lua error. files, pick and programs wait, so they run only in a line.
package pearuser

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import forms "../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"
import "archive"
import "conf"
import "helix"
import "listing"
import "terminal"
import "text"
import "host"

Primitive :: struct {
    group, name: cstring,
    function:    lua.CFunction,
}

// (hole host-primitives :tags (extract pearuser pome) :sev gap) one table under the global pearuser; shared groups (text, language_servers, pick, find, programs, clipboard, command_line, paths, binds, say) go to the host, each app adding its own (tabs, listing, files, drives, sidebar...) and pearline.lua's ops split the same way.
PRIMITIVES := [?]Primitive {
    {"tabs", "shown", tabs_shown},
    {"tabs", "count", tabs_count},
    {"tabs", "show", tabs_show},
    {"tabs", "open", tabs_open},
    {"tabs", "open_new", tabs_open_new},
    {"tabs", "open_at", tabs_open_at},
    {"tabs", "close", tabs_close},
    {"tabs", "view", tabs_view},
    {"tabs", "kind", tabs_kind},
    {"tabs", "ring", tabs_ring},
    {"tabs", "latest", tabs_latest},
    {"tabs", "folder", tabs_folder},
    {"tabs", "locked", tabs_locked},
    {"tabs", "lock", tabs_lock},
    {"tabs", "unlock", tabs_unlock},
    {"tabs", "make_terminal", tabs_make_terminal},
    {"tabs", "open_terminal", tabs_open_terminal},
    {"tabs", "make_listing", tabs_make_listing},
    {"tabs", "grammars", tabs_grammars},
    {"tabs", "save", tabs_save},
    {"binds", "rows", binds_rows},
    {"listing", "go", listing_go},
    {"listing", "selection", listing_selection},
    {"listing", "cursor", listing_cursor},
    {"listing", "select", listing_select},
    {"listing", "back", listing_back},
    {"listing", "up", listing_up},
    {"listing", "forward", listing_forward},
    {"listing", "rename_begin", listing_rename_begin},
    {"listing", "rename_end", listing_rename_end},
    {"listing", "renames", listing_renames},
    {"text", "selection", text_selection},
    {"text", "has_selection", text_has_selection},
    {"text", "replace_selection", text_replace_selection},
    {"text", "delete_selection", text_delete_selection},
    {"text", "move", text_move},
    {"text", "extend", text_extend},
    {"text", "delete", text_delete},
    {"text", "new_line", text_new_line},
    {"text", "collapse", text_collapse},
    {"text", "select_all", text_select_all},
    {"text", "select_line", text_select_line},
    {"text", "comment_toggle", text_comment_toggle},
    {"text", "insert_indent", text_insert_indent},
    {"text", "indent", text_indent},
    {"text", "dedent", text_dedent},
    {"text", "move_lines", text_move_lines},
    {"text", "duplicate_lines", text_duplicate_lines},
    {"text", "line", text_line},
    {"text", "undo", text_undo},
    {"text", "redo", text_redo},
    {"text", "syntax_step", text_syntax_step},
    {"text", "select_object", text_select_object},
    {"text", "caret_centered", text_caret_centered},
    {"text", "center_caret", text_center_caret},
    {"text", "uncenter_caret", text_uncenter_caret},
    {"text", "diagnostic_next", text_diagnostic_next},
    {"text", "diagnostic_previous", text_diagnostic_previous},
    {"text", "complete", text_complete},
    {"language_servers", "diagnostics", language_servers_diagnostics},
    // (hole definition-same-tab :tags editor :sev gap) (text :definition same-tab) is not read: caret_word_definition | open_tab always opens a new tab.
    {"language_servers", "definition", language_servers_definition},
    {"language_servers", "references", language_servers_references},
    {"language_servers", "format", language_servers_format},
    {"language_servers", "formats_on_save", language_servers_formats_on_save},
    {"language_servers", "rename", language_servers_rename},
    {"language_servers", "rename_at", language_servers_rename_at},
    {"language_servers", "symbols", language_servers_symbols},
    // (hole lsp-code-actions :tags editor :sev gap) no op lists a server's code actions to run one through the edit picker.
    {"workspace", "folder", workspace_folder},
    {"workspace", "go", workspace_go},
    {"files", "copy", files_copy},
    {"files", "move", files_move},
    {"files", "extract", files_extract},
    {"files", "trash", files_trash},
    {"files", "rename", files_rename},
    {"pick", "file", pick_file},
    {"pick", "folder", pick_folder},
    {"pick", "grep", pick_grep},
    {"pick", "line", pick_line},
    {"pick", "row", pick_row},
    {"find", "open", find_open},
    {"programs", "run", programs_run},
    {"programs", "shell", programs_shell},
    {"programs", "test", programs_test},
    {"drives", "at_cursor", drives_at_cursor},
    {"drives", "eject", drives_eject},
    {"listing", "shape", listing_shape},
    {"listing", "set_shape", listing_set_shape},
    {"bookmarks", "list", bookmarks_list},
    {"bookmarks", "add", bookmarks_add},
    {"bookmarks", "remove", bookmarks_remove},
    {"bookmarks", "order", bookmarks_order},
    {"sidebar", "shown", sidebar_shown},
    {"sidebar", "show", sidebar_show},
    {"sidebar", "hide", sidebar_hide},
    {"sidebar", "focused", sidebar_focused},
    {"sidebar", "focus", sidebar_focus},
    {"sidebar", "unfocus", sidebar_unfocus},
    {"preview", "shown", preview_shown},
    {"preview", "show", preview_show},
    {"preview", "hide", preview_hide},
    {"clipboard", "set", clipboard_set},
    {"clipboard", "paste", clipboard_paste},
    {"command_line", "stage", command_line_stage},
    {"command_line", "clear", command_line_clear},
    {"command_line", "type", command_line_type},
    {"path_bar", "type", path_bar_type_primitive},
    {"request", "answer", request_answer_primitive},
    {"request", "cancel", request_cancel_primitive},
    {"request", "type_name", request_type_name_primitive},
    {"request", "next_filter", request_next_filter_primitive},
    {"overlay", "open", overlay_open},
    {"overlay", "toggle", overlay_toggle},
    {"paths", "resolve", paths_resolve},
    {"paths", "exists", paths_exists},
}

// The global pearuser, with say beside the groups.
primitives_open :: proc(state: ^lua.State) {
    lua.newtable(state)
    for primitive in PRIMITIVES {
        if lua.getfield(state, -1, primitive.group) != c.int(lua.TTABLE) {
            lua.pop(state, 1)
            lua.newtable(state)
            lua.pushvalue(state, -1)
            lua.setfield(state, -3, primitive.group)
        }
        lua.pushcfunction(state, primitive.function)
        lua.setfield(state, -2, primitive.name)
        lua.pop(state, 1)
    }
    lua.pushcfunction(state, host.line_say)
    lua.setfield(state, -2, "say")
    lua.setglobal(state, "pearuser")
}

@(private = "file")
give :: proc(state: ^lua.State, value: host.Lua_Value) -> c.int {
    host.lua_value_push(state, value)
    return 1
}

// Temp-allocated.
@(private = "file")
text_argument :: proc(state: ^lua.State, position: c.int) -> string {
    length: c.size_t
    text := lua.L_checkstring(state, position, &length)
    return strings.clone(string((cast([^]u8)text)[:length]), context.temp_allocator)
}

// A list of strings. Temp-allocated.
@(private = "file")
texts_argument :: proc(state: ^lua.State, position: c.int) -> []string {
    lua.L_checktype(state, position, c.int(lua.TTABLE))
    texts := make([]string, int(lua.rawlen(state, position)), context.temp_allocator)
    for &each, index in texts {
        if lua.rawgeti(state, position, lua.Integer(index + 1)) != c.int(lua.TSTRING) {
            host.fail(state, fmt.tprintf("item %d of argument %d is not a string", index + 1, position))
        }
        each = host.lua_string(state, -1)
        lua.pop(state, 1)
    }
    return texts
}

// A list of tables, each with a string label and value. Temp-allocated.
@(private = "file")
rows_argument :: proc(state: ^lua.State, position: c.int) -> []host.Given_Row {
    lua.L_checktype(state, position, c.int(lua.TTABLE))
    rows := make([]host.Given_Row, int(lua.rawlen(state, position)), context.temp_allocator)
    for &each, index in rows {
        if lua.rawgeti(state, position, lua.Integer(index + 1)) != c.int(lua.TTABLE) {
            host.fail(state, fmt.tprintf("item %d of argument %d is not a table", index + 1, position))
        }
        each = {row_field(state, index, "label"), row_field(state, index, "value")}
        lua.pop(state, 1)
    }
    return rows
}

// The string field name of the table on top of the stack, item index of a rows argument.
@(private = "file")
row_field :: proc(state: ^lua.State, index: int, name: cstring) -> string {
    if lua.getfield(state, -1, name) != c.int(lua.TSTRING) {
        host.fail(state, fmt.tprintf("item %d has no string %s", index + 1, name))
    }
    defer lua.pop(state, 1)
    return host.lua_string(state, -1)
}

@(private = "file")
tab_argument :: proc(state: ^lua.State, pearuser: ^Pearuser, position: c.int) -> Shown {
    number := int(lua.L_checkinteger(state, position))
    switch {
    case number == 0:
        return Workspace_Terminal{}
    case number >= 1 && number <= len(pearuser.tabs):
        return Tab_Index(number - 1)
    }
    host.fail(state, fmt.tprintf("no tab %d", number))
    return Workspace_Terminal{}
}

// Not the workspace terminal, which has no lock, never closes and stays a terminal.
@(private = "file")
own_tab_argument :: proc(state: ^lua.State, pearuser: ^Pearuser, position: c.int) -> Tab_Index {
    index, is_tab := tab_argument(state, pearuser, position).(Tab_Index)
    if !is_tab {
        host.fail(state, "the workspace terminal has no lock, never closes and stays a terminal")
    }
    return index
}

@(private = "file")
listing_argument :: proc(state: ^lua.State, pearuser: ^Pearuser, position: c.int) -> ^listing.Listing {
    shown, is_listing := &pearuser.tabs[own_tab_argument(state, pearuser, position)].body.(listing.Listing)
    if !is_listing {
        host.fail(state, fmt.tprintf("tab %d is not a listing", lua.tointeger(state, position)))
    }
    return shown
}

@(private = "file")
text_tab_argument :: proc(state: ^lua.State, pearuser: ^Pearuser, position: c.int) -> ^text.Text {
    shown, is_text := tab_text(&pearuser.tabs[own_tab_argument(state, pearuser, position)])
    if !is_text {
        host.fail(state, fmt.tprintf("tab %d is not a text tab", lua.tointeger(state, position)))
    }
    return shown
}

// The shown text tab's text, or every name a listing renames, which a text op acts on at once.
// (hole host-primitives) a tab number to texts via pearuser.tabs; a host hook from the number to []text.Text, pome giving its one text.
@(private = "file")
edited_texts_argument :: proc(state: ^lua.State, pearuser: ^Pearuser, position: c.int) -> []text.Text {
    tab := &pearuser.tabs[own_tab_argument(state, pearuser, position)]
    if shown, is_listing := &tab.body.(listing.Listing); is_listing {
        if names, renaming := listing.renaming_texts(shown); renaming {
            return names
        }
    }
    shown, is_text := tab_text(tab)
    if !is_text {
        host.fail(state, fmt.tprintf("tab %d is not a text tab, nor renaming", lua.tointeger(state, position)))
    }
    return ([^]text.Text)(shown)[:1]
}

@(private = "file")
target_argument :: proc(state: ^lua.State, position: c.int) -> text.Target {
    name := text_argument(state, position)
    target, ok := text.target_read(name)
    if !ok {
        host.fail(state, fmt.tprintf("%q is not one of %s", name, text.target_names()))
    }
    return target
}

@(private = "file")
direction_argument :: proc(state: ^lua.State, position: c.int) -> helix.Line_Direction {
    switch name := text_argument(state, position); name {
    case "up":
        return .Up
    case "down":
        return .Down
    case:
        host.fail(state, fmt.tprintf("%q is not up or down", name))
    }
    return .Up
}

// ~ is home. Temp-allocated.
@(private = "file")
folder_argument :: proc(state: ^lua.State, position: c.int) -> string {
    folder := host.home_expand(text_argument(state, position))
    if !os.is_dir(folder) {
        host.fail(state, fmt.tprintf("not a folder: %s", folder))
    }
    return folder
}

// A primitive that waits is called in a line, with no popup up.
@(private = "file")
waits_check :: proc(state: ^lua.State, pearuser: ^Pearuser, name: string, popup: bool) {
    if !host.line_known(state) {
        host.fail(state, fmt.tprintf("%s waits, so it runs only in a line", name))
    }
    if popup && host.popup_up(pearuser) {
        host.fail(state, "answer the popup first")
    }
}

@(private = "file")
tab_number :: proc(shown: Shown) -> int {
    switch index in shown {
    case Workspace_Terminal:
        return 0
    case Tab_Index:
        return int(index) + 1
    }
    return 0
}

@(private = "file")
tabs_shown :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, tab_number(pearuser_of(state).shown))
}

@(private = "file")
tabs_count :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, len(pearuser_of(state).tabs))
}

@(private = "file")
tabs_show :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    pearuser.shown = tab_argument(state, pearuser, 1)
    return 0
}

// A path inside an archive a listing holds opens as enter opens it.
@(private = "file")
tabs_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    path := text_argument(state, 1)
    if !archive_path_take(state, pearuser, path) {
        tab_open(pearuser, existing_path(state, path))
    }
    return 0
}

// A folder gets a tab of its own, not the files tab shown last.
@(private = "file")
tabs_open_new :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    path := text_argument(state, 1)
    if !archive_path_take(state, pearuser, path) {
        tab_open_new(pearuser, existing_path(state, path))
    }
    return 0
}

// Whether path is inside an archive, which opens it.
@(private = "file")
archive_path_take :: proc(state: ^lua.State, pearuser: ^Pearuser, path: string) -> bool {
    file, _, inside := archive.path_split(path)
    if !inside {
        return false
    }
    if problem, opened := archive_path_open(pearuser, file, path); !opened {
        host.fail(state, problem)
    }
    return true
}

@(private = "file")
existing_path :: proc(state: ^lua.State, path: string) -> string {
    if !os.exists(path) {
        host.fail(state, fmt.tprintf("no such file %s", path))
    }
    return path
}

// (path, line, column): the caret on line and column, counted from 1, when path opens as text;
// column is 1 when it is left out.
@(private = "file")
tabs_open_at :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    path := text_argument(state, 1)
    line := int(lua.L_checkinteger(state, 2))
    column := int(lua.L_optinteger(state, 3, 1))
    tab_open(pearuser, existing_path(state, path))
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if shown, is_text := &pearuser.tabs[index].body.(text.Text); is_text && ui.path_string(&shown.path) == path {
            text.go_to(shown, {line - 1, column - 1})
        }
    }
    return 0
}

@(private = "file")
tabs_close :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    tab_close(pearuser, own_tab_argument(state, pearuser, 1))
    return 0
}

// listing, archive, text, conf, image or terminal; the grammar tab has none.
@(private = "file")
tabs_view :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    switch index in tab_argument(state, pearuser, 1) {
    case Workspace_Terminal:
        return give(state, VIEW_NAMES[.Terminal])
    case Tab_Index:
        if view, has_view := tab_view(&pearuser.tabs[index]); has_view {
            return give(state, VIEW_NAMES[view])
        }
    }
    return host.fail(state, "the grammar tab has no view")
}

// files, editor, terminal, grammar or overlay.
@(private = "file")
tabs_kind :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    switch index in tab_argument(state, pearuser, 1) {
    case Workspace_Terminal:
        return give(state, KIND_NAMES[.Terminal])
    case Tab_Index:
        return give(state, KIND_NAMES[tab_kind(&pearuser.tabs[index])])
    }
    return 0
}

// (kind): its tabs' numbers, in the row's order.
@(private = "file")
tabs_ring :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    members := ring(pearuser_of(state), kind_argument(state, 1))
    lua.createtable(state, c.int(len(members)), 0)
    for member, position in members {
        host.lua_value_push(state, tab_number(member))
        lua.rawseti(state, -2, lua.Integer(position + 1))
    }
    return 1
}

// (kind): the number of its tab shown last.
@(private = "file")
tabs_latest :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    kind := kind_argument(state, 1)
    latest, found := kind_latest(pearuser_of(state), kind)
    if !found {
        return host.fail(state, fmt.tprintf("no %s tab is open", KIND_NAMES[kind]))
    }
    return give(state, tab_number(latest))
}

@(private = "file")
kind_argument :: proc(state: ^lua.State, position: c.int) -> Tab_Kind {
    name := text_argument(state, position)
    kind, known := host.choice_read(name, KIND_NAMES)
    if !known {
        host.fail(state, fmt.tprintf("%q is not files, editor, terminal, grammar or overlay", name))
    }
    return kind
}

// A listing's own, a file's, a terminal's cwd; the workspace terminal's is the workspace.
@(private = "file")
tabs_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    switch index in tab_argument(state, pearuser, 1) {
    case Workspace_Terminal:
        return give(state, ui.path_string(&pearuser.workspace))
    case Tab_Index:
        if folder, has_folder := tab_folder(&pearuser.tabs[index]); has_folder {
            return give(state, folder)
        }
    }
    return host.fail(state, "this tab has no folder")
}

@(private = "file")
tabs_locked :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    return give(state, pearuser.tabs[own_tab_argument(state, pearuser, 1)].locked)
}

@(private = "file")
tabs_lock :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    pearuser.tabs[own_tab_argument(state, pearuser, 1)].locked = true
    return 0
}

@(private = "file")
tabs_unlock :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    pearuser.tabs[own_tab_argument(state, pearuser, 1)].locked = false
    return 0
}

// (tab, folder): the tab becomes a shell there.
@(private = "file")
tabs_make_terminal :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    tab_terminal(&pearuser.tabs[own_tab_argument(state, pearuser, 1)], folder_argument(state, 2))
    return 0
}

// (folder): a new terminal tab there.
@(private = "file")
tabs_open_terminal :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shell: terminal.Terminal
    terminal.open(&shell, folder_argument(state, 1))
    tab_add(pearuser_of(state), shell)
    return 0
}

// (tab, folder): the tab becomes a listing there; a terminal running a job refuses.
@(private = "file")
tabs_make_listing :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    tab := &pearuser.tabs[own_tab_argument(state, pearuser, 1)]
    folder := folder_argument(state, 2)
    if shell, is_terminal := &tab.body.(terminal.Terminal); is_terminal && terminal.busy(shell) {
        return host.fail(state, terminal.REFUSAL_TEXTS[.Busy])
    }
    tab_listing(tab, folder)
    return 0
}

// The grammar tab's number, opening it if none is.
@(private = "file")
tabs_grammars :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, tab_number(grammar_tab_index(pearuser_of(state))))
}

// (tab, folder), inside an archive a listing holds too.
@(private = "file")
listing_go :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    shown := listing_argument(state, pearuser, 1)
    path := host.home_expand(text_argument(state, 2))
    if file, _, inside := archive.path_split(path); inside {
        if problem, went := archive_folder_go(pearuser, shown, file, path); !went {
            return host.fail(state, problem)
        }
        return 0
    }
    listing.go(shown, folder_argument(state, 2))
    return 0
}

@(private = "file")
listing_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, listing.selected_paths(listing_argument(state, pearuser_of(state), 1)))
}

// (tab): the entry at its cursor.
@(private = "file")
listing_cursor :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    path, found := listing.cursor_path(listing_argument(state, pearuser_of(state), 1))
    if !found {
        return host.fail(state, "no entry at the cursor")
    }
    return give(state, path)
}

// (tab, paths): these and nothing else, each in the listing's folder.
@(private = "file")
listing_select :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shown := listing_argument(state, pearuser_of(state), 1)
    if missing, selected := listing.select_paths(shown, texts_argument(state, 2)); !selected {
        return host.fail(state, fmt.tprintf("not in this folder: %s", missing))
    }
    return 0
}

// The cursor lands on the folder left.
@(private = "file")
listing_up :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    listing.up(listing_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
listing_back :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    listing.back(listing_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
listing_forward :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    listing.forward(listing_argument(state, pearuser_of(state), 1))
    return 0
}

// The selected entries' names, else the cursor's, are typed in at once, each caret at its end.
@(private = "file")
listing_rename_begin :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, begun := listing.rename_begin(listing_argument(state, pearuser_of(state), 1)); !begun {
        return host.fail(state, problem)
    }
    return 0
}

@(private = "file")
listing_rename_end :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    listing.rename_end(listing_argument(state, pearuser_of(state), 1))
    return 0
}

// Gives the paths renamed and the names typed for them, of those changed.
@(private = "file")
listing_renames :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    paths, names, renaming := listing.renames(listing_argument(state, pearuser_of(state), 1))
    if !renaming {
        return host.fail(state, "the listing is not renaming")
    }
    give(state, paths)
    give(state, names)
    return 2
}

// The selected text; none selected is empty text.
@(private = "file")
text_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    selected := make([dynamic]string, context.temp_allocator)
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        if part, has := text.selection(&each); has {
            append(&selected, part)
        }
    }
    return give(state, strings.join(selected[:], "\n", context.temp_allocator))
}

@(private = "file")
text_has_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        if _, selected := text.selection(&each); selected {
            return give(state, true)
        }
    }
    return give(state, false)
}

// (tab, text): in place of the selection, or at the caret.
@(private = "file")
text_replace_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    value := text_argument(state, 2)
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.selection_replace(&each, value)
    }
    return 0
}

// Gives false when nothing was selected.
@(private = "file")
text_delete_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    deleted := false
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        deleted = text.selection_delete(&each) || deleted
    }
    return give(state, deleted)
}

// (tab, target)
@(private = "file")
text_move :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    target := target_argument(state, 2)
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.move(&each, target)
    }
    return 0
}

// (tab, target)
@(private = "file")
text_extend :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    target := target_argument(state, 2)
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.extend(&each, target)
    }
    return 0
}

// (tab, target): gives false when nothing went.
@(private = "file")
text_delete :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    target := target_argument(state, 2)
    deleted := false
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        deleted = text.delete_to(&each, target) || deleted
    }
    return give(state, deleted)
}

@(private = "file")
text_new_line :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.new_line(text_tab_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
text_collapse :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.collapse(&each)
    }
    return 0
}

@(private = "file")
text_select_all :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.select_all(&each)
    }
    return 0
}

@(private = "file")
text_select_line :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        text.line_select(&each)
    }
    return 0
}

@(private = "file")
text_comment_toggle :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.comment_toggle(text_tab_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
text_insert_indent :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    text.insert_indent(text_tab_argument(state, pearuser, 1), pearuser.settings.indent)
    return 0
}

@(private = "file")
text_indent :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    text.indent_lines(text_tab_argument(state, pearuser, 1), pearuser.settings.indent)
    return 0
}

@(private = "file")
text_dedent :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    text.dedent_lines(text_tab_argument(state, pearuser, 1), pearuser.settings.indent)
    return 0
}

// (tab, up or down): gives false when nothing moved, at the text's end.
@(private = "file")
text_move_lines :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, text.lines_move(text_tab_argument(state, pearuser_of(state), 1), direction_argument(state, 2)))
}

// (tab, up or down)
@(private = "file")
text_duplicate_lines :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.lines_duplicate(text_tab_argument(state, pearuser_of(state), 1), direction_argument(state, 2))
    return 0
}

// (tab, step): gives false when the selection stayed as it was.
@(private = "file")
text_syntax_step :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shown := text_tab_argument(state, pearuser_of(state), 1)
    name := text_argument(state, 2)
    step, known := text.syntax_step_read(name)
    if !known {
        return host.fail(state, fmt.tprintf("%q is not one of %s", name, text.syntax_step_names()))
    }
    return selecting_give(state, text.syntax_step(shown, step))
}

// (tab, object, part): gives false when the selection stayed as it was.
@(private = "file")
text_select_object :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shown := text_tab_argument(state, pearuser_of(state), 1)
    object_name, part_name := text_argument(state, 2), text_argument(state, 3)
    object, object_known := text.object_read(object_name)
    if !object_known {
        return host.fail(state, fmt.tprintf("%q is not one of %s", object_name, text.object_names()))
    }
    part, part_known := text.object_part_read(part_name)
    if !part_known {
        return host.fail(state, fmt.tprintf("%q is not one of %s", part_name, text.object_part_names()))
    }
    return selecting_give(state, text.select_object(shown, object, part))
}

@(private = "file")
text_caret_centered :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, text_tab_argument(state, pearuser_of(state), 1).caret_centered)
}

@(private = "file")
text_center_caret :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.center_caret(text_tab_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
text_uncenter_caret :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.uncenter_caret(text_tab_argument(state, pearuser_of(state), 1))
    return 0
}

@(private = "file")
selecting_give :: proc(state: ^lua.State, selecting: helix.Selecting) -> c.int {
    switch selecting {
    case .Changed:
        return give(state, true)
    case .Unchanged:
        return give(state, false)
    case .No_Syntax:
        return host.fail(state, fmt.tprintf("tab %d has no syntax tree: its grammar is not built, or helix knows no language for it", lua.tointeger(state, 1)))
    }
    return 0
}

// The caret's line and its line ending.
@(private = "file")
text_line :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    lines := make([dynamic]string, context.temp_allocator)
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        append(&lines, text.caret_line_text(&each))
    }
    return give(state, strings.concatenate(lines[:], context.temp_allocator))
}

// (tab): gives false when it has no diagnostic.
@(private = "file")
text_diagnostic_next :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, text.diagnostic_next(text_tab_argument(state, pearuser_of(state), 1)))
}

// (tab): a completion list at the caret from its servers.
@(private = "file")
text_complete :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    text.complete(text_tab_argument(state, pearuser_of(state), 1))
    return 0
}

// (tab): gives false when it has no diagnostic.
@(private = "file")
text_diagnostic_previous :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, text.diagnostic_previous(text_tab_argument(state, pearuser_of(state), 1)))
}

// (tab): waits for the definitions of the name at its caret; gives each as PATH:LINE:COLUMN,
// counted from 1, and none when its servers found none.
@(private = "file")
language_servers_definition :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.definition", false)
    return places_wait(state, pearuser, helix.language_servers_definition(pearuser.language_servers, text_tab_argument(state, pearuser, 1).document))
}

// (tab): its references, its declaration with them, as language_servers.definition.
@(private = "file")
language_servers_references :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.references", false)
    return places_wait(state, pearuser, helix.language_servers_references(pearuser.language_servers, text_tab_argument(state, pearuser, 1).document))
}

// (tab, name): the places of the symbols named exactly name in its servers' workspace, each on
// its name, as language_servers.definition.
@(private = "file")
language_servers_symbols :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.symbols", false)
    name := text_argument(state, 2)
    return places_wait(state, pearuser, helix.language_servers_symbols(pearuser.language_servers, text_tab_argument(state, pearuser, 1).document, name))
}

// Once asked, a line already waiting for places ends, and this one waits in its place.
@(private = "file")
places_wait :: proc(state: ^lua.State, pearuser: ^Pearuser, asked: bool) -> c.int {
    if !asked {
        return host.fail(state, "no language server follows this tab")
    }
    if waiting, has := pearuser.places_asked.?; has {
        host.line_drop(pearuser, waiting.line)
    }
    pearuser.places_asked = host.Places_Asked{state}
    return host.line_wait(state)
}

// (tab): waits for its text to be formatted, as one undo step; gives true once it is, false when
// nothing formats it. A format already waited for ends.
@(private = "file")
language_servers_format :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.format", false)
    index := own_tab_argument(state, pearuser, 1)
    if !text.format(text_tab_argument(state, pearuser, 1), pearuser.settings.indent) {
        return host.fail(state, "no language server follows this tab")
    }
    if waiting, has := pearuser.formatting_asked.?; has {
        host.line_drop(pearuser, waiting.line)
    }
    pearuser.formatting_asked = host.Formatting_Asked{state, u64(pearuser.tabs[index].number)}
    return host.line_wait(state)
}

// (tab, name): waits for its servers' edit that renames the name at its caret to name, then for
// the picker that lists the lines it changes; gives what accepting it said. An edit already
// waited for ends.
@(private = "file")
language_servers_rename :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.rename", true)
    name := text_argument(state, 2)
    return edit_wait(state, pearuser, helix.language_servers_rename(pearuser.language_servers, text_tab_argument(state, pearuser, 1).document, name))
}

// (tab, path, line, column, name): as language_servers.rename, of the symbol at line and column,
// counted from 1, of path; tab's servers are asked.
@(private = "file")
language_servers_rename_at :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "language_servers.rename_at", true)
    path := text_argument(state, 2)
    line := int(lua.L_checkinteger(state, 3)) - 1
    column := int(lua.L_checkinteger(state, 4)) - 1
    name := text_argument(state, 5)
    if line < 0 || column < 0 {
        return host.fail(state, "a line and column count from 1")
    }
    document := text_tab_argument(state, pearuser, 1).document
    return edit_wait(state, pearuser, helix.language_servers_rename_at(pearuser.language_servers, document, path, line, column, name))
}

// Once asked, a line already waiting for an edit ends, and this one waits in its place.
@(private = "file")
edit_wait :: proc(state: ^lua.State, pearuser: ^Pearuser, asked: bool) -> c.int {
    if !asked {
        return host.fail(state, "no language server follows this tab")
    }
    if waiting, has := pearuser.edit_asked.?; has {
        host.line_drop(pearuser, waiting.line)
    }
    pearuser.edit_asked = host.Edit_Asked{state}
    return host.line_wait(state)
}

// (tab): whether languages.toml's auto-format asks for its text to be formatted as it is saved;
// false for a tab that is not a text.
@(private = "file")
language_servers_formats_on_save :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    shown, is_text := tab_text(&pearuser.tabs[own_tab_argument(state, pearuser, 1)])
    return give(state, is_text && text.formats_on_save(shown))
}

// Gives every file's, open or not, by path and then line: tables of a path, a line counted from
// 1, a severity (error, warning, information or hint) and a message.
@(private = "file")
language_servers_diagnostics :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    found := helix.language_servers_file_diagnostics(pearuser_of(state).language_servers)
    lua.createtable(state, c.int(len(found)), 0)
    for each, index in found {
        lua.createtable(state, 0, 4)
        host.lua_value_push(state, each.path)
        lua.setfield(state, -2, "path")
        host.lua_value_push(state, each.line + 1)
        lua.setfield(state, -2, "line")
        host.lua_value_push(state, text.SEVERITY_NAMES[each.severity])
        lua.setfield(state, -2, "severity")
        host.lua_value_push(state, each.message)
        lua.setfield(state, -2, "message")
        lua.rawseti(state, -2, lua.Integer(index + 1))
    }
    return 1
}

// Gives false when there was nothing to undo.
@(private = "file")
text_undo :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    undone := false
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        undone = text.undo(&each) || undone
    }
    return give(state, undone)
}

// Gives false when there was nothing to redo.
@(private = "file")
text_redo :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    redone := false
    for &each in edited_texts_argument(state, pearuser_of(state), 1) {
        redone = text.redo(&each) || redone
    }
    return give(state, redone)
}

@(private = "file")
workspace_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, ui.path_string(&pearuser_of(state).workspace))
}

// The workspace terminal cds there, which makes it the workspace.
@(private = "file")
workspace_go :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    if refusal, refused := terminal.go(&pearuser.workspace_terminal, folder_argument(state, 1)).?; refused {
        return host.fail(state, fmt.tprintf("the workspace terminal cannot cd: %s", terminal.REFUSAL_TEXTS[refusal]))
    }
    return 0
}

// (paths, folder): gives where they are now. Paths inside an archive are extracted first.
@(private = "file")
files_copy :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "files.copy", false)
    paths := texts_argument(state, 1)
    folder := folder_argument(state, 2)
    return file_operation_start(state, pearuser, "copy", paths, copy_work_make(pearuser, folder))
}

@(private = "file")
files_move :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "files.move", false)
    paths := texts_argument(state, 1)
    folder := folder_argument(state, 2)
    return file_operation_start(state, pearuser, "move", paths, Move_Work{ui.path_of(folder)})
}

// (paths, folder): archives whole and paths inside them; folder is made when it is not there.
@(private = "file")
files_extract :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "files.extract", false)
    paths := texts_argument(state, 1)
    folder := host.home_expand(text_argument(state, 2))
    return file_operation_start(state, pearuser, "extract", paths, Extract_Work{ui.path_of(folder), passwords_clone(pearuser)})
}

// The freedesktop home trash.
@(private = "file")
files_trash :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "files.trash", false)
    return file_operation_start(state, pearuser, "trash", texts_argument(state, 1), Trash_Work{})
}

// (paths, names): each path the name beside it, in its own folder.
@(private = "file")
files_rename :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "files.rename", false)
    paths, names := texts_argument(state, 1), texts_argument(state, 2)
    if len(paths) != len(names) {
        return host.fail(state, fmt.tprintf("%d paths, but %d names", len(paths), len(names)))
    }
    kept := make([]string, len(names))
    for name, index in names {
        kept[index] = strings.clone(name)
    }
    return file_operation_start(state, pearuser, "rename", paths, Rename_Work{kept})
}

@(private = "file")
file_operation_start :: proc(state: ^lua.State, pearuser: ^Pearuser, name: string, paths: []string, work: File_Work) -> c.int {
    return file_run_wait(pearuser, state, name, paths, work)
}

// (tab): ctrl+f's popup over it, the shown text or listing tab. It does not wait.
@(private = "file")
find_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    index := own_tab_argument(state, pearuser, 1)
    if shown, is_tab := pearuser.shown.(Tab_Index); !is_tab || shown != index {
        return host.fail(state, "a find works on the shown tab")
    }
    if host.popup_up(pearuser) {
        return host.fail(state, "answer the popup first")
    }
    if problem, opened := find_popup_open(pearuser, index); !opened {
        return host.fail(state, problem)
    }
    return 0
}

// (folder): a file under it, by fuzzy match.
@(private = "file")
pick_file :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return pick_start(state, .File)
}

@(private = "file")
pick_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return pick_start(state, .Folder)
}

// (folder): a line of a file under it, found by its text; gives the path and the line, counted
// from 1.
@(private = "file")
pick_grep :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return pick_start(state, .Grep)
}

@(private = "file")
pick_start :: proc(state: ^lua.State, kind: host.Pick_Kind) -> c.int {
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "pick", true)
    host.picker_open(pearuser, kind, folder_argument(state, 1), state)
    return host.line_wait(state)
}

// (lines): one of them.
@(private = "file")
pick_line :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "pick.line", true)
    lines := texts_argument(state, 1)
    rows := make([]host.Given_Row, len(lines), context.temp_allocator)
    for each, index in lines {
        rows[index] = {each, each}
    }
    host.picker_open_rows(pearuser, rows, state)
    return host.line_wait(state)
}

// (rows): each a table of a label, matched and shown, and the value the pick gives.
@(private = "file")
pick_row :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "pick.row", true)
    host.picker_open_rows(pearuser, rows_argument(state, 1), state)
    return host.line_wait(state)
}

// (program, arguments...): gives its output; a nonzero exit is an error with its stderr.
@(private = "file")
programs_run :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return program_start(state, .Output)
}

// (text): bash -c text, as programs.run.
@(private = "file")
programs_shell :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "programs.shell", false)
    command := text_argument(state, 1)
    return host.run_wait(pearuser, state, .Output, command, "", host.Shell_Work(strings.clone(command)))
}

// (program, arguments...): true on exit 0.
@(private = "file")
programs_test :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return program_start(state, .Test)
}

@(private = "file")
program_start :: proc(state: ^lua.State, giving: host.Giving) -> c.int {
    pearuser := pearuser_of(state)
    waits_check(state, pearuser, "programs", false)
    if lua.gettop(state) == 0 {
        return host.fail(state, "programs take a program, then its arguments")
    }
    words := make([]string, lua.gettop(state), context.temp_allocator)
    for &word, index in words {
        word = text_argument(state, c.int(index + 1))
    }
    owned := make([]string, len(words))
    for word, index in words {
        owned[index] = strings.clone(word)
    }
    return host.run_wait(pearuser, state, giving, words[0], "", host.Program_Work(owned))
}

// The device path of the drive at places' cursor.
@(private = "file")
drives_at_cursor :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    rows := places_rows(pearuser)
    if pearuser.places.cursor < len(rows) {
        if drive, is_drive := rows[pearuser.places.cursor].(Place_Drive); is_drive {
            return give(state, pearuser.drives.devices[drive].path)
        }
    }
    return host.fail(state, "put the cursor on a drive in places")
}

// (device path): unmounts, locks, or powers off a removable disk, as figer's eject does.
@(private = "file")
drives_eject :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, ejected := drive_eject(pearuser_of(state), text_argument(state, 1)); !ejected {
        return host.fail(state, problem)
    }
    return 0
}

// (folder): how the config lays out the folder's listing: lines or grid.
@(private = "file")
listing_shape :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    folder, _ := filepath.clean(host.home_expand(text_argument(state, 1)), context.temp_allocator)
    return give(state, SHAPE_NAMES[folder_shape(&pearuser_of(state).configuration, folder)])
}

// (folder, shape): each (listing ...) form of the folder takes shape, in its place in the config;
// with none, one is added at the end. The folders under it with no form of their own follow it.
@(private = "file")
listing_set_shape :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    folder, _ := filepath.clean(host.home_expand(text_argument(state, 1)), context.temp_allocator)
    word := text_argument(state, 2)
    shape, known := ui.List_Shape.Lines, false
    for name, candidate in SHAPE_NAMES {
        if name == word {
            shape, known = candidate, true
        }
    }
    if !known {
        return host.fail(state, fmt.tprintf("no such shape %q: lines or grid", word))
    }
    config := config_file(pearuser)
    read: []u8
    if os.exists(config) {
        read_problem: os.Error
        if read, read_problem = os.read_entire_file(config, context.temp_allocator); read_problem != nil {
            return host.fail(state, fmt.tprintf("cannot read %s: %s", config, os.error_string(read_problem)))
        }
    }
    form := fmt.tprintf("(listing :folder %s :shape %s)", conf_quote(host.home_shorten(folder)), SHAPE_NAMES[shape])
    written := strings.builder_make(context.temp_allocator)
    replaced := false
    for piece in conf.cut(config, string(read), context.temp_allocator) {
        if found, is_listing := piece_field(config, piece, "listing", "folder"); is_listing && clean_home_expand(found) == folder {
            strings.write_string(&written, form)
            replaced = true
            continue
        }
        strings.write_string(&written, piece.bytes)
    }
    if !replaced {
        if strings.builder_len(written) > 0 && !strings.has_suffix(strings.to_string(written), "\n") {
            strings.write_byte(&written, '\n')
        }
        strings.write_string(&written, strings.concatenate({form, "\n"}, context.temp_allocator))
    }
    if write_problem := ui.file_replace_with_string(config, strings.to_string(written)); write_problem != nil {
        return host.fail(state, fmt.tprintf("cannot write %s: %s", config, os.error_string(write_problem)))
    }
    return 0
}

// The folders, ~ expanded.
@(private = "file")
bookmarks_list :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    bookmarks := pearuser_of(state).configuration.bookmarks
    folders := make([]string, len(bookmarks), context.temp_allocator)
    for bookmark, index in bookmarks {
        folders[index] = host.home_expand(bookmark)
    }
    return give(state, folders)
}

// (folder): a (bookmark :path ...) form at the end of the config.
@(private = "file")
bookmarks_add :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    form := bookmark_form(folder_argument(state, 1))
    config := config_file(pearuser)
    file, open_problem := os.open(config, {.Write, .Append, .Create})
    if open_problem != nil {
        return host.fail(state, fmt.tprintf("cannot open %s: %s", config, os.error_string(open_problem)))
    }
    defer os.close(file)
    if _, write_problem := os.write_string(file, strings.concatenate({form, "\n"}, context.temp_allocator)); write_problem != nil {
        return host.fail(state, fmt.tprintf("cannot write %s: %s", config, os.error_string(write_problem)))
    }
    return 0
}

// (folder): each (bookmark ...) form of it is taken out of the config, with the rest of its line.
@(private = "file")
bookmarks_remove :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    folder, _ := filepath.clean(host.home_expand(text_argument(state, 1)), context.temp_allocator)
    config := config_file(pearuser)
    read, read_problem := os.read_entire_file(config, context.temp_allocator)
    if read_problem != nil {
        return host.fail(state, fmt.tprintf("cannot read %s: %s", config, os.error_string(read_problem)))
    }
    kept := strings.builder_make(context.temp_allocator)
    removed, line_end_dropped := false, true
    for piece in conf.cut(config, string(read), context.temp_allocator) {
        bytes := piece.bytes
        if _, is_filler := piece.kind.(conf.Filler); is_filler && !line_end_dropped {
            newline := strings.index_byte(bytes, '\n')
            bytes = bytes[newline + 1:] if newline >= 0 else ""
        }
        line_end_dropped = true
        if is_bookmark_of(config, piece, folder) {
            removed, line_end_dropped = true, false
            continue
        }
        strings.write_string(&kept, bytes)
    }
    if !removed {
        return host.fail(state, fmt.tprintf("no bookmark of %s in %s", folder, config))
    }
    if write_problem := ui.file_replace_with_string(config, strings.to_string(kept)); write_problem != nil {
        return host.fail(state, fmt.tprintf("cannot write %s: %s", config, os.error_string(write_problem)))
    }
    return 0
}

// (folders): the bookmarks in this order, each named once. Each (bookmark ...) form keeps its
// place in the config, and takes the folder that is now there.
@(private = "file")
bookmarks_order :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    order := texts_argument(state, 1)
    for &folder in order {
        folder, _ = filepath.clean(host.home_expand(folder), context.temp_allocator)
    }
    config := config_file(pearuser)
    read, read_problem := os.read_entire_file(config, context.temp_allocator)
    if read_problem != nil {
        return host.fail(state, fmt.tprintf("cannot read %s: %s", config, os.error_string(read_problem)))
    }
    pieces := conf.cut(config, string(read), context.temp_allocator)
    held := make([dynamic]string, context.temp_allocator)
    for piece in pieces {
        if folder, is_bookmark := bookmark_folder(config, piece); is_bookmark {
            append(&held, folder)
        }
    }
    sorted_held, sorted_order := slice.clone(held[:], context.temp_allocator), slice.clone(order, context.temp_allocator)
    slice.sort(sorted_held)
    slice.sort(sorted_order)
    if !slice.equal(sorted_held, sorted_order) {
        return host.fail(state, "the order must name each bookmark once")
    }
    written := strings.builder_make(context.temp_allocator)
    next := 0
    for piece in pieces {
        if _, is_bookmark := bookmark_folder(config, piece); is_bookmark {
            strings.write_string(&written, bookmark_form(order[next]))
            next += 1
            continue
        }
        strings.write_string(&written, piece.bytes)
    }
    if write_problem := ui.file_replace_with_string(config, strings.to_string(written)); write_problem != nil {
        return host.fail(state, fmt.tprintf("cannot write %s: %s", config, os.error_string(write_problem)))
    }
    return 0
}

@(private = "file")
is_bookmark_of :: proc(config: string, piece: conf.Piece, folder: string) -> bool {
    found, is_bookmark := bookmark_folder(config, piece)
    return is_bookmark && found == folder
}

// The folder a (bookmark ...) piece names, ~ expanded and cleaned. Temp-allocated.
@(private = "file")
bookmark_folder :: proc(config: string, piece: conf.Piece) -> (folder: string, is_bookmark: bool) {
    path := piece_field(config, piece, "bookmark", "path") or_return
    return clean_home_expand(path), true
}

// :key's text in a piece that is a form of kind. Temp-allocated.
@(private = "file")
piece_field :: proc(config: string, piece: conf.Piece, kind, key: cstring) -> (text: string, of_kind: bool) {
    if _, is_form := piece.kind.(conf.Form); !is_form {
        return
    }
    file := forms.read_text_at(strings.clone_to_cstring(config, context.temp_allocator), strings.clone_to_cstring(piece.bytes, context.temp_allocator), i32(piece.line))
    defer forms.close(file)
    for &form in forms.items(forms.all(file)) {
        if forms.kind(&form) == kind {
            return strings.clone(string(forms.field_text(file, &form, key)), context.temp_allocator), true
        }
    }
    return
}

// Temp-allocated.
@(private = "file")
clean_home_expand :: proc(path: string) -> string {
    cleaned, _ := filepath.clean(host.home_expand(path), context.temp_allocator)
    return cleaned
}

// Temp-allocated.
@(private = "file")
bookmark_form :: proc(folder: string) -> string {
    return fmt.tprintf("(bookmark :path %s)", conf_quote(host.home_shorten(folder)))
}

// text as a "quoted" form value. Temp-allocated.
@(private = "file")
conf_quote :: proc(text: string) -> string {
    quoted, _ := strings.replace_all(text, "\\", "\\\\", context.temp_allocator)
    quoted, _ = strings.replace_all(quoted, "\"", "\\\"", context.temp_allocator)
    return strings.concatenate({"\"", quoted, "\""}, context.temp_allocator)
}

// Temp-allocated.
@(private = "file")
config_file :: proc(pearuser: ^Pearuser) -> string {
    return ui.path_expand(fmt.tprintf("~/.config/%s", pearuser.config_path))
}

// The binds that count in the shown view, as pick.row takes them: a label of the
// keys, the line and its first word's op's description, and the line as the value.
@(private = "file")
binds_rows :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    shown, has_view := shown_view(pearuser)
    counting := make([dynamic]Bind, context.temp_allocator)
    keys_width, line_width := 0, 0
    for bind in pearuser.configuration.binds {
        if bind_in_scope(pearuser, bind, shown, has_view) {
            append(&counting, bind)
            keys_width, line_width = max(keys_width, len(bind.keys)), max(line_width, len(bind.line))
        }
    }
    descriptions := make(map[string]string, context.temp_allocator)
    lua.getglobal(state, "pearline")
    for op in host.described_take(state) {
        descriptions[op.name] = op.description
    }
    lua.createtable(state, c.int(len(counting)), 0)
    for bind, index in counting {
        first_word := strings.fields(bind.line, context.temp_allocator)
        description := len(first_word) > 0 ? descriptions[first_word[0]] : ""
        label := strings.join({strings.left_justify(bind.keys, keys_width, " ", context.temp_allocator), strings.left_justify(bind.line, line_width, " ", context.temp_allocator), description}, "  ", context.temp_allocator)
        lua.createtable(state, 0, 2)
        host.lua_value_push(state, label)
        lua.setfield(state, -2, "label")
        host.lua_value_push(state, bind.line)
        lua.setfield(state, -2, "value")
        lua.rawseti(state, -2, lua.Integer(index + 1))
    }
    return 1
}

@(private = "file")
sidebar_shown :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, pearuser_of(state).sidebar_shown)
}

@(private = "file")
sidebar_show :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser_of(state).sidebar_shown = true
    return 0
}

// The keys go back to the area.
@(private = "file")
sidebar_hide :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    pearuser.sidebar_shown = false
    area_focus(pearuser)
    return 0
}

// Whether the sidebar is the pane that has the keys.
@(private = "file")
sidebar_focused :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, pearuser_of(state).pane == .Sidebar)
}

@(private = "file")
sidebar_focus :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    if !pearuser.sidebar_shown {
        return host.fail(state, "the sidebar is hidden")
    }
    pearuser.pane = .Sidebar
    return 0
}

@(private = "file")
sidebar_unfocus :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    area_focus(pearuser_of(state))
    return 0
}

// Whether the panel right of the area is up.
@(private = "file")
preview_shown :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, pearuser_of(state).preview_shown)
}

@(private = "file")
preview_show :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser_of(state).preview_shown = true
    return 0
}

@(private = "file")
preview_hide :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser_of(state).preview_shown = false
    return 0
}

// (text): the command line opens with it, and enter runs it.
@(private = "file")
clipboard_set :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    ui.clipboard_set(pearuser_of(state), text_argument(state, 1))
    return 0
}

// The clipboard's text comes in later, typed into what has the keys.
@(private = "file")
clipboard_paste :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    ui.clipboard_request(pearuser_of(state))
    return 0
}

// (line): the command line opens holding line and a space, for what comes next.
@(private = "file")
command_line_stage :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    field_open(pearuser, &pearuser.command_line, strings.concatenate({text_argument(state, 1), " "}, context.temp_allocator))
    return 0
}

// (paths): the file dialog's answer.
@(private = "file")
request_answer_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, answered := request_answer(pearuser_of(state), texts_argument(state, 1)); !answered {
        return host.fail(state, problem)
    }
    return 0
}

@(private = "file")
request_cancel_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, cancelled := request_cancel(pearuser_of(state)); !cancelled {
        return host.fail(state, problem)
    }
    return 0
}

@(private = "file")
request_type_name_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, typing := request_name_type(pearuser_of(state)); !typing {
        return host.fail(state, problem)
    }
    return 0
}

@(private = "file")
request_next_filter_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, moved := request_filter_next(pearuser_of(state)); !moved {
        return host.fail(state, problem)
    }
    return 0
}

// The command line opens empty.
@(private = "file")
command_line_type :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    field_open(pearuser, &pearuser.command_line, "")
    return 0
}

// Its text goes, and it closes.
@(private = "file")
command_line_clear :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    field_set(pearuser, &pearuser.command_line, "")
    pearuser.command_line.typing = false
    return 0
}

@(private = "file")
path_bar_type_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    path_bar_type(pearuser_of(state))
    return 0
}

// A tab of the shipped Lua with the user's functions in place of the shipped ones.
@(private = "file")
overlay_open :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, opened := lua_overlay_open(pearuser_of(state)); !opened {
        return host.fail(state, problem)
    }
    return 0
}

// (tab): what saving it says.
@(private = "file")
tabs_save :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    said, saved := tab_save(pearuser, own_tab_argument(state, pearuser, 1))
    if !saved {
        return host.fail(state, said)
    }
    return give(state, said)
}

// (tab): the function at its caret goes between the user's and the shipped one.
@(private = "file")
overlay_toggle :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    overlay, is_overlay := &pearuser.tabs[own_tab_argument(state, pearuser, 1)].body.(Lua_Overlay)
    if !is_overlay {
        return host.fail(state, fmt.tprintf("tab %d is not the Lua overlay", lua.tointeger(state, 1)))
    }
    if problem, toggled := host.overlay_toggle(pearuser, &overlay.text); !toggled {
        return host.fail(state, problem)
    }
    return 0
}

// (path): a relative one is under the shown tab's folder, as line_folder says. ~ is home.
@(private = "file")
paths_resolve :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, host.line_path_resolve(pearuser_of(state), text_argument(state, 1)))
}

@(private = "file")
paths_exists :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return give(state, os.exists(text_argument(state, 1)))
}
