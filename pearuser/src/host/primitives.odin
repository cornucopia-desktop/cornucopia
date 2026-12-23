// The primitives both apps give Lua, under the global host: texts, language servers, picks,
// programs, the clipboard and paths. A text is named by the app's number for it, as host.shown()
// gives; each app adds its own primitives under its own global.
package host

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"
import lua "vendor:lua/5.4"
import "../helix"
import "../text"

Primitive :: struct {
    group, name: cstring,
    function:    lua.CFunction,
}

@(private = "file")
PRIMITIVES := [?]Primitive {
    {"binds", "rows", binds_rows},
    {"command_line", "stage", command_line_stage},
    {"command_line", "clear", command_line_clear},
    {"command_line", "type", command_line_type},
    {"text", "selection", text_selection},
    {"text", "has_selection", text_has_selection},
    {"text", "replace_selection", text_replace_selection},
    {"text", "select_matches", text_select_matches},
    {"text", "select_regex", text_select_regex},
    {"text", "caret_line", text_caret_line},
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
    {"grammars", "open", grammars_open_give},
    {"workspace", "folder", workspace_folder},
    {"pick", "file", pick_file},
    {"pick", "folder", pick_folder},
    {"pick", "grep", pick_grep},
    {"pick", "line", pick_line},
    {"pick", "row", pick_row},
    {"programs", "run", programs_run},
    {"programs", "shell", programs_shell},
    {"programs", "test", programs_test},
    {"clipboard", "set", clipboard_set},
    {"clipboard", "paste", clipboard_paste},
    {"paths", "resolve", paths_resolve},
    {"paths", "exists", paths_exists},
    {"paths", "shown_file", paths_shown_file},
    {"paths", "shown_folder", paths_shown_folder},
}

// The global host: its groups, with say and shown beside them.
@(private = "package")
primitives_open :: proc(state: ^lua.State) {
    primitives_global(state, "host", PRIMITIVES[:])
    lua.getglobal(state, "host")
    lua.pushcfunction(state, line_say)
    lua.setfield(state, -2, "say")
    lua.pushcfunction(state, shown_give)
    lua.setfield(state, -2, "shown")
    lua.pop(state, 1)
}

// A global of name with each primitive in its group's table.
primitives_global :: proc(state: ^lua.State, name: cstring, primitives: []Primitive) {
    lua.newtable(state)
    for primitive in primitives {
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
    lua.setglobal(state, name)
}

// The number of what the app shows.
@(private = "file")
shown_give :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    return give(state, host.hooks.shown(host))
}

// The text the app's number names.
@(private = "file")
text_at_argument :: proc(state: ^lua.State, host: ^Host, position: c.int) -> ^text.Text {
    number := int(lua.L_checkinteger(state, position))
    shown, is_text := host.hooks.text_at(host, number)
    if !is_text {
        fail(state, fmt.tprintf("%d is not a text", number))
    }
    return shown
}

// The texts an edit acts on at once: the app's number's text, or what it edits as texts.
@(private = "file")
edited_at_argument :: proc(state: ^lua.State, host: ^Host, position: c.int) -> []text.Text {
    number := int(lua.L_checkinteger(state, position))
    edited, is_text := host.hooks.edited_at(host, number)
    if !is_text {
        fail(state, fmt.tprintf("%d is not a text, nor edited as texts", number))
    }
    return edited
}

give :: proc(state: ^lua.State, value: Lua_Value) -> c.int {
    lua_value_push(state, value)
    return 1
}

// Temp-allocated.
text_argument :: proc(state: ^lua.State, position: c.int) -> string {
    length: c.size_t
    text := lua.L_checkstring(state, position, &length)
    return strings.clone(string((cast([^]u8)text)[:length]), context.temp_allocator)
}

// A list of strings. Temp-allocated.
texts_argument :: proc(state: ^lua.State, position: c.int) -> []string {
    lua.L_checktype(state, position, c.int(lua.TTABLE))
    texts := make([]string, int(lua.rawlen(state, position)), context.temp_allocator)
    for &each, index in texts {
        if lua.rawgeti(state, position, lua.Integer(index + 1)) != c.int(lua.TSTRING) {
            fail(state, fmt.tprintf("item %d of argument %d is not a string", index + 1, position))
        }
        each = lua_string(state, -1)
        lua.pop(state, 1)
    }
    return texts
}

// A list of tables, each with a string label and value. Temp-allocated.
@(private = "file")
rows_argument :: proc(state: ^lua.State, position: c.int) -> []Given_Row {
    lua.L_checktype(state, position, c.int(lua.TTABLE))
    rows := make([]Given_Row, int(lua.rawlen(state, position)), context.temp_allocator)
    for &each, index in rows {
        if lua.rawgeti(state, position, lua.Integer(index + 1)) != c.int(lua.TTABLE) {
            fail(state, fmt.tprintf("item %d of argument %d is not a table", index + 1, position))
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
        fail(state, fmt.tprintf("item %d has no string %s", index + 1, name))
    }
    defer lua.pop(state, 1)
    return lua_string(state, -1)
}

@(private = "file")
target_argument :: proc(state: ^lua.State, position: c.int) -> text.Target {
    name := text_argument(state, position)
    target, ok := text.target_read(name)
    if !ok {
        fail(state, fmt.tprintf("%q is not one of %s", name, text.target_names()))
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
        fail(state, fmt.tprintf("%q is not up or down", name))
    }
    return .Up
}

// ~ is home. Temp-allocated.
folder_argument :: proc(state: ^lua.State, position: c.int) -> string {
    folder := home_expand(text_argument(state, position))
    if !os.is_dir(folder) {
        fail(state, fmt.tprintf("not a folder: %s", folder))
    }
    return folder
}

// A primitive that waits is called in a line, with no popup up.
waits_check :: proc(state: ^lua.State, host: ^Host, name: string, popup: bool) {
    if !line_known(state) {
        fail(state, fmt.tprintf("%s waits, so it runs only in a line", name))
    }
    if popup && popup_up(host) {
        fail(state, "answer the popup first")
    }
}

// The selected text; none selected is empty text.
@(private = "file")
text_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    selected := make([dynamic]string, context.temp_allocator)
    for &each in edited_at_argument(state, host_of(state), 1) {
        if part, has := text.selection(&each); has {
            append(&selected, part)
        }
    }
    return give(state, strings.join(selected[:], "\n", context.temp_allocator))
}

@(private = "file")
text_has_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    for &each in edited_at_argument(state, host_of(state), 1) {
        if _, selected := text.selection(&each); selected {
            return give(state, true)
        }
    }
    return give(state, false)
}

// (tab, text): in place of the selection, or at the caret.
@(private = "file")
text_replace_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    value := text_argument(state, 2)
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.selection_replace(&each, value)
    }
    return 0
}

// (tab, query): every match selected; false when there is none.
@(private = "file")
text_select_matches :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    query := text_argument(state, 2)
    return give(state, text.matches_select(text_at_argument(state, host_of(state), 1), query))
}

// (tab, pattern): every match of a regular expression selected.
@(private = "file")
text_select_regex :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    pattern := text_argument(state, 2)
    if problem := text.regex_select(text_at_argument(state, host_of(state), 1), pattern); problem != "" {
        return fail(state, problem)
    }
    return 0
}

// (tab): the caret's line, from 1.
@(private = "file")
text_caret_line :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, text.caret_line(text_at_argument(state, host_of(state), 1)) + 1)
}

// Gives false when nothing was selected.
@(private = "file")
text_delete_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    deleted := false
    for &each in edited_at_argument(state, host_of(state), 1) {
        deleted = text.selection_delete(&each) || deleted
    }
    return give(state, deleted)
}

// (tab, target)
@(private = "file")
text_move :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    target := target_argument(state, 2)
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.move(&each, target)
    }
    return 0
}

// (tab, target)
@(private = "file")
text_extend :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    target := target_argument(state, 2)
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.extend(&each, target)
    }
    return 0
}

// (tab, target): gives false when nothing went.
@(private = "file")
text_delete :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    target := target_argument(state, 2)
    deleted := false
    for &each in edited_at_argument(state, host_of(state), 1) {
        deleted = text.delete_to(&each, target) || deleted
    }
    return give(state, deleted)
}

@(private = "file")
text_new_line :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.new_line(text_at_argument(state, host_of(state), 1))
    return 0
}

@(private = "file")
text_collapse :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.collapse(&each)
    }
    return 0
}

@(private = "file")
text_select_all :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.select_all(&each)
    }
    return 0
}

@(private = "file")
text_select_line :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    for &each in edited_at_argument(state, host_of(state), 1) {
        text.line_select(&each)
    }
    return 0
}

@(private = "file")
text_comment_toggle :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.comment_toggle(text_at_argument(state, host_of(state), 1))
    return 0
}

@(private = "file")
text_insert_indent :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    text.insert_indent(text_at_argument(state, host, 1), host.settings.indent)
    return 0
}

@(private = "file")
text_indent :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    text.indent_lines(text_at_argument(state, host, 1), host.settings.indent)
    return 0
}

@(private = "file")
text_dedent :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    text.dedent_lines(text_at_argument(state, host, 1), host.settings.indent)
    return 0
}

// (tab, up or down): gives false when nothing moved, at the text's end.
@(private = "file")
text_move_lines :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, text.lines_move(text_at_argument(state, host_of(state), 1), direction_argument(state, 2)))
}

// (tab, up or down)
@(private = "file")
text_duplicate_lines :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.lines_duplicate(text_at_argument(state, host_of(state), 1), direction_argument(state, 2))
    return 0
}

// (tab, step): gives false when the selection stayed as it was.
@(private = "file")
text_syntax_step :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    shown := text_at_argument(state, host_of(state), 1)
    name := text_argument(state, 2)
    step, known := text.syntax_step_read(name)
    if !known {
        return fail(state, fmt.tprintf("%q is not one of %s", name, text.syntax_step_names()))
    }
    return selecting_give(state, text.syntax_step(shown, step))
}

// (tab, object, part): gives false when the selection stayed as it was.
@(private = "file")
text_select_object :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    shown := text_at_argument(state, host_of(state), 1)
    object_name, part_name := text_argument(state, 2), text_argument(state, 3)
    object, object_known := text.object_read(object_name)
    if !object_known {
        return fail(state, fmt.tprintf("%q is not one of %s", object_name, text.object_names()))
    }
    part, part_known := text.object_part_read(part_name)
    if !part_known {
        return fail(state, fmt.tprintf("%q is not one of %s", part_name, text.object_part_names()))
    }
    return selecting_give(state, text.select_object(shown, object, part))
}

@(private = "file")
text_caret_centered :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, text_at_argument(state, host_of(state), 1).caret_centered)
}

@(private = "file")
text_center_caret :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.center_caret(text_at_argument(state, host_of(state), 1))
    return 0
}

@(private = "file")
text_uncenter_caret :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.uncenter_caret(text_at_argument(state, host_of(state), 1))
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
        return fail(state, fmt.tprintf("tab %d has no syntax tree: its grammar is not built, or helix knows no language for it", lua.tointeger(state, 1)))
    }
    return 0
}

// The caret's line and its line ending.
@(private = "file")
text_line :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    lines := make([dynamic]string, context.temp_allocator)
    for &each in edited_at_argument(state, host_of(state), 1) {
        append(&lines, text.caret_line_text(&each))
    }
    return give(state, strings.concatenate(lines[:], context.temp_allocator))
}

// (tab): gives false when it has no diagnostic.
@(private = "file")
text_diagnostic_next :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, text.diagnostic_next(text_at_argument(state, host_of(state), 1)))
}

// (tab): a completion list at the caret from its servers.
@(private = "file")
text_complete :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    text.complete(text_at_argument(state, host_of(state), 1))
    return 0
}

// (tab): gives false when it has no diagnostic.
@(private = "file")
text_diagnostic_previous :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, text.diagnostic_previous(text_at_argument(state, host_of(state), 1)))
}

// (tab): waits for the definitions of the name at its caret; gives each as PATH:LINE:COLUMN,
// counted from 1, and none when its servers found none.
@(private = "file")
language_servers_definition :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.definition", false)
    return places_wait(state, host, helix.language_servers_definition(host.language_servers, text_at_argument(state, host, 1).document))
}

// (tab): its references, its declaration with them, as language_servers.definition.
@(private = "file")
language_servers_references :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.references", false)
    return places_wait(state, host, helix.language_servers_references(host.language_servers, text_at_argument(state, host, 1).document))
}

// (tab, name): the places of the symbols named exactly name in its servers' workspace, each on
// its name, as language_servers.definition.
@(private = "file")
language_servers_symbols :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.symbols", false)
    name := text_argument(state, 2)
    return places_wait(state, host, helix.language_servers_symbols(host.language_servers, text_at_argument(state, host, 1).document, name))
}

// Once asked, a line already waiting for places ends, and this one waits in its place.
@(private = "file")
places_wait :: proc(state: ^lua.State, host: ^Host, asked: bool) -> c.int {
    if !asked {
        return fail(state, "no language server follows this tab")
    }
    if waiting, has := host.places_asked.?; has {
        line_drop(host, waiting.line)
    }
    host.places_asked = Places_Asked{state}
    return line_wait(state)
}

// (tab): waits for its text to be formatted, as one undo step; gives true once it is, false when
// nothing formats it. A format already waited for ends.
@(private = "file")
language_servers_format :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.format", false)
    shown := text_at_argument(state, host, 1)
    if !text.format(shown, host.settings.indent) {
        return fail(state, "no language server follows this tab")
    }
    if waiting, has := host.formatting_asked.?; has {
        line_drop(host, waiting.line)
    }
    host.formatting_asked = Formatting_Asked{state, shown.id}
    return line_wait(state)
}

// (tab, name): waits for its servers' edit that renames the name at its caret to name, then for
// the picker that lists the lines it changes; gives what accepting it said. An edit already
// waited for ends.
@(private = "file")
language_servers_rename :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.rename", true)
    name := text_argument(state, 2)
    return edit_wait(state, host, helix.language_servers_rename(host.language_servers, text_at_argument(state, host, 1).document, name))
}

// (tab, path, line, column, name): as language_servers.rename, of the symbol at line and column,
// counted from 1, of path; tab's servers are asked.
@(private = "file")
language_servers_rename_at :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "language_servers.rename_at", true)
    path := text_argument(state, 2)
    line := int(lua.L_checkinteger(state, 3)) - 1
    column := int(lua.L_checkinteger(state, 4)) - 1
    name := text_argument(state, 5)
    if line < 0 || column < 0 {
        return fail(state, "a line and column count from 1")
    }
    document := text_at_argument(state, host, 1).document
    return edit_wait(state, host, helix.language_servers_rename_at(host.language_servers, document, path, line, column, name))
}

// Once asked, a line already waiting for an edit ends, and this one waits in its place.
@(private = "file")
edit_wait :: proc(state: ^lua.State, host: ^Host, asked: bool) -> c.int {
    if !asked {
        return fail(state, "no language server follows this tab")
    }
    if waiting, has := host.edit_asked.?; has {
        line_drop(host, waiting.line)
    }
    host.edit_asked = Edit_Asked{state}
    return line_wait(state)
}

// (tab): whether languages.toml's auto-format asks for its text to be formatted as it is saved;
// false for a tab that is not a text.
@(private = "file")
language_servers_formats_on_save :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    shown, is_text := host.hooks.text_at(host, int(lua.L_checkinteger(state, 1)))
    return give(state, is_text && text.formats_on_save(shown))
}

// Gives every file's, open or not, by path and then line: tables of a path, a line counted from
// 1, a severity (error, warning, information or hint) and a message.
@(private = "file")
language_servers_diagnostics :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    found := helix.language_servers_file_diagnostics(host_of(state).language_servers)
    lua.createtable(state, c.int(len(found)), 0)
    for each, index in found {
        lua.createtable(state, 0, 4)
        lua_value_push(state, each.path)
        lua.setfield(state, -2, "path")
        lua_value_push(state, each.line + 1)
        lua.setfield(state, -2, "line")
        lua_value_push(state, text.SEVERITY_NAMES[each.severity])
        lua.setfield(state, -2, "severity")
        lua_value_push(state, each.message)
        lua.setfield(state, -2, "message")
        lua.rawseti(state, -2, lua.Integer(index + 1))
    }
    return 1
}

// Gives false when there was nothing to undo.
@(private = "file")
text_undo :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    undone := false
    for &each in edited_at_argument(state, host_of(state), 1) {
        undone = text.undo(&each) || undone
    }
    return give(state, undone)
}

// Gives false when there was nothing to redo.
@(private = "file")
text_redo :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    redone := false
    for &each in edited_at_argument(state, host_of(state), 1) {
        redone = text.redo(&each) || redone
    }
    return give(state, redone)
}

// The grammars popup.
@(private = "file")
grammars_open_give :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    if popup_up(host) {
        return fail(state, "answer the popup first")
    }
    grammars_open(host)
    return 0
}

@(private = "file")
workspace_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    return give(state, host.hooks.workspace(host))
}

// (folder): a file under it, by fuzzy match.
@(private = "file")
pick_file :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return pick_start(state, .File)
}

@(private = "file")
pick_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return pick_start(state, .Folder)
}

// (folder): a line of a file under it, found by its text; gives the path and the line, counted
// from 1.
@(private = "file")
pick_grep :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return pick_start(state, .Grep)
}

@(private = "file")
pick_start :: proc(state: ^lua.State, kind: Pick_Kind) -> c.int {
    host := host_of(state)
    waits_check(state, host, "pick", true)
    picker_open(host, kind, folder_argument(state, 1), state)
    return line_wait(state)
}

// (lines): one of them.
@(private = "file")
pick_line :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "pick.line", true)
    lines := texts_argument(state, 1)
    rows := make([]Given_Row, len(lines), context.temp_allocator)
    for each, index in lines {
        rows[index] = {each, each}
    }
    picker_open_rows(host, rows, state)
    return line_wait(state)
}

// (rows): each a table of a label, matched and shown, and the value the pick gives.
@(private = "file")
pick_row :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "pick.row", true)
    picker_open_rows(host, rows_argument(state, 1), state)
    return line_wait(state)
}

// (program, arguments...): gives its output; a nonzero exit is an error with its stderr.
@(private = "file")
programs_run :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return program_start(state, .Output)
}

// (text): bash -c text, as programs.run.
@(private = "file")
programs_shell :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    waits_check(state, host, "programs.shell", false)
    command := text_argument(state, 1)
    return run_wait(host, state, .Output, command, "", Shell_Work(strings.clone(command)))
}

// (program, arguments...): true on exit 0.
@(private = "file")
programs_test :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return program_start(state, .Test)
}

@(private = "file")
program_start :: proc(state: ^lua.State, giving: Giving) -> c.int {
    host := host_of(state)
    waits_check(state, host, "programs", false)
    if lua.gettop(state) == 0 {
        return fail(state, "programs take a program, then its arguments")
    }
    words := make([]string, lua.gettop(state), context.temp_allocator)
    for &word, index in words {
        word = text_argument(state, c.int(index + 1))
    }
    owned := make([]string, len(words))
    for word, index in words {
        owned[index] = strings.clone(word)
    }
    return run_wait(host, state, giving, words[0], "", Program_Work(owned))
}

// (text): the command line opens with it, and enter runs it.
@(private = "file")
clipboard_set :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    ui.clipboard_set(host_of(state), text_argument(state, 1))
    return 0
}

// The clipboard's text comes in later, typed into what has the keys.
@(private = "file")
clipboard_paste :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    ui.clipboard_request(host_of(state))
    return 0
}

// (path): a relative one is under the shown tab's folder, as line_folder says. ~ is home.
@(private = "file")
paths_resolve :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, line_path_resolve(host_of(state), text_argument(state, 1)))
}

@(private = "file")
paths_exists :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    return give(state, os.exists(text_argument(state, 1)))
}

// The shown text's file, else nil.
@(private = "file")
paths_shown_file :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    path, ok := shown_path(host_of(state))
    if !ok || os.is_dir(path) {
        lua.pushnil(state)
        return 1
    }
    return give(state, path)
}

// The shown text's folder, or its file's; else where lines run.
@(private = "file")
paths_shown_folder :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    context.allocator = context.temp_allocator
    host := host_of(state)
    path, ok := shown_path(host)
    switch {
    case !ok:
        return give(state, host.hooks.folder(host))
    case os.is_dir(path):
        return give(state, path)
    }
    return give(state, filepath.dir(path))
}

@(private = "file")
shown_path :: proc(host: ^Host) -> (path: string, ok: bool) {
    shown := host.hooks.text_at(host, host.hooks.shown(host)) or_return
    path = ui.path_string(&shown.path)
    return path, path != ""
}

// The binds that count where the app is now, as pick.row takes them: a label of the
// keys, the line and its first word's op's description, and the line as the value.
@(private = "file")
binds_rows :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    counting := make([dynamic]Bind, context.temp_allocator)
    keys_width, line_width := 0, 0
    for bind in host.settings.binds {
        if host.hooks.bind_in_scope(host, bind) {
            append(&counting, bind)
            keys_width, line_width = max(keys_width, len(bind.keys)), max(line_width, len(bind.line))
        }
    }
    descriptions := make(map[string]string, context.temp_allocator)
    lua.getglobal(state, "pearline")
    for op in described_take(state) {
        descriptions[op.name] = op.description
    }
    lua.createtable(state, c.int(len(counting)), 0)
    for bind, index in counting {
        first_word := strings.fields(bind.line, context.temp_allocator)
        description := len(first_word) > 0 ? descriptions[first_word[0]] : ""
        label := strings.join({strings.left_justify(bind.keys, keys_width, " ", context.temp_allocator), strings.left_justify(bind.line, line_width, " ", context.temp_allocator), description}, "  ", context.temp_allocator)
        lua.createtable(state, 0, 2)
        lua_value_push(state, label)
        lua.setfield(state, -2, "label")
        lua_value_push(state, bind.line)
        lua.setfield(state, -2, "value")
        lua.rawseti(state, -2, lua.Integer(index + 1))
    }
    return 1
}

// (line): the command line opens holding line and a space, for what comes next.
@(private = "file")
command_line_stage :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    field_open(host, &host.command_line, strings.concatenate({text_argument(state, 1), " "}, context.temp_allocator))
    return 0
}

// The command line opens empty.
@(private = "file")
command_line_type :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    field_open(host, &host.command_line, "")
    return 0
}

// Its text goes, and it closes.
@(private = "file")
command_line_clear :: proc "c" (state: ^lua.State) -> c.int {
    context = lua_context()
    host := host_of(state)
    field_set(host, &host.command_line, "")
    host.command_line.typing = false
    return 0
}
