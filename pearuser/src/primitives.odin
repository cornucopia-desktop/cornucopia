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
import "listing"
import "terminal"
import "text"
import "host"

PRIMITIVES := [?]host.Primitive {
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
    {"workspace", "go", workspace_go},
    {"files", "copy", files_copy},
    {"files", "move", files_move},
    {"files", "extract", files_extract},
    {"files", "trash", files_trash},
    {"files", "rename", files_rename},
    {"find", "open", find_open},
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
}

// The global pearuser: what only pearuser gives Lua; the rest is the global host.
primitives_open :: proc(state: ^lua.State) {
    host.primitives_global(state, "pearuser", PRIMITIVES[:])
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
    return host.give(state, tab_number(pearuser_of(state).shown))
}

@(private = "file")
tabs_count :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return host.give(state, len(pearuser_of(state).tabs))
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
    path := host.text_argument(state, 1)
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
    path := host.text_argument(state, 1)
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
    path := host.text_argument(state, 1)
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
        return host.give(state, VIEW_NAMES[.Terminal])
    case Tab_Index:
        if view, has_view := tab_view(&pearuser.tabs[index]); has_view {
            return host.give(state, VIEW_NAMES[view])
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
        return host.give(state, KIND_NAMES[.Terminal])
    case Tab_Index:
        return host.give(state, KIND_NAMES[tab_kind(&pearuser.tabs[index])])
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
    return host.give(state, tab_number(latest))
}

@(private = "file")
kind_argument :: proc(state: ^lua.State, position: c.int) -> Tab_Kind {
    name := host.text_argument(state, position)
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
        return host.give(state, ui.path_string(&pearuser.workspace))
    case Tab_Index:
        if folder, has_folder := tab_folder(&pearuser.tabs[index]); has_folder {
            return host.give(state, folder)
        }
    }
    return host.fail(state, "this tab has no folder")
}

@(private = "file")
tabs_locked :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    return host.give(state, pearuser.tabs[own_tab_argument(state, pearuser, 1)].locked)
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
    tab_terminal(&pearuser.tabs[own_tab_argument(state, pearuser, 1)], host.folder_argument(state, 2))
    return 0
}

// (folder): a new terminal tab there.
@(private = "file")
tabs_open_terminal :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shell: terminal.Terminal
    terminal.open(&shell, host.folder_argument(state, 1))
    tab_add(pearuser_of(state), shell)
    return 0
}

// (tab, folder): the tab becomes a listing there; a terminal running a job refuses.
@(private = "file")
tabs_make_listing :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    tab := &pearuser.tabs[own_tab_argument(state, pearuser, 1)]
    folder := host.folder_argument(state, 2)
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
    return host.give(state, tab_number(grammar_tab_index(pearuser_of(state))))
}

// (tab, folder), inside an archive a listing holds too.
@(private = "file")
listing_go :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    shown := listing_argument(state, pearuser, 1)
    path := host.home_expand(host.text_argument(state, 2))
    if file, _, inside := archive.path_split(path); inside {
        if problem, went := archive_folder_go(pearuser, shown, file, path); !went {
            return host.fail(state, problem)
        }
        return 0
    }
    listing.go(shown, host.folder_argument(state, 2))
    return 0
}

@(private = "file")
listing_selection :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    return host.give(state, listing.selected_paths(listing_argument(state, pearuser_of(state), 1)))
}

// (tab): the entry at its cursor.
@(private = "file")
listing_cursor :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    path, found := listing.cursor_path(listing_argument(state, pearuser_of(state), 1))
    if !found {
        return host.fail(state, "no entry at the cursor")
    }
    return host.give(state, path)
}

// (tab, paths): these and nothing else, each in the listing's folder.
@(private = "file")
listing_select :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    shown := listing_argument(state, pearuser_of(state), 1)
    if missing, selected := listing.select_paths(shown, host.texts_argument(state, 2)); !selected {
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
    host.give(state, paths)
    host.give(state, names)
    return 2
}

// The workspace terminal cds there, which makes it the workspace.
@(private = "file")
workspace_go :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    if refusal, refused := terminal.go(&pearuser.workspace_terminal, host.folder_argument(state, 1)).?; refused {
        return host.fail(state, fmt.tprintf("the workspace terminal cannot cd: %s", terminal.REFUSAL_TEXTS[refusal]))
    }
    return 0
}

// (paths, folder): gives where they are now. Paths inside an archive are extracted first.
@(private = "file")
files_copy :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    host.waits_check(state, pearuser, "files.copy", false)
    paths := host.texts_argument(state, 1)
    folder := host.folder_argument(state, 2)
    return file_operation_start(state, pearuser, "copy", paths, copy_work_make(pearuser, folder))
}

@(private = "file")
files_move :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    host.waits_check(state, pearuser, "files.move", false)
    paths := host.texts_argument(state, 1)
    folder := host.folder_argument(state, 2)
    return file_operation_start(state, pearuser, "move", paths, Move_Work{ui.path_of(folder)})
}

// (paths, folder): archives whole and paths inside them; folder is made when it is not there.
@(private = "file")
files_extract :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    host.waits_check(state, pearuser, "files.extract", false)
    paths := host.texts_argument(state, 1)
    folder := host.home_expand(host.text_argument(state, 2))
    return file_operation_start(state, pearuser, "extract", paths, Extract_Work{ui.path_of(folder), passwords_clone(pearuser)})
}

// The freedesktop home trash.
@(private = "file")
files_trash :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    host.waits_check(state, pearuser, "files.trash", false)
    return file_operation_start(state, pearuser, "trash", host.texts_argument(state, 1), Trash_Work{})
}

// (paths, names): each path the name beside it, in its own folder.
@(private = "file")
files_rename :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    host.waits_check(state, pearuser, "files.rename", false)
    paths, names := host.texts_argument(state, 1), host.texts_argument(state, 2)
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

// The device path of the drive at places' cursor.
@(private = "file")
drives_at_cursor :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    rows := places_rows(pearuser)
    if pearuser.places.cursor < len(rows) {
        if drive, is_drive := rows[pearuser.places.cursor].(Place_Drive); is_drive {
            return host.give(state, pearuser.drives.devices[drive].path)
        }
    }
    return host.fail(state, "put the cursor on a drive in places")
}

// (device path): unmounts, locks, or powers off a removable disk, as figer's eject does.
@(private = "file")
drives_eject :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, ejected := drive_eject(pearuser_of(state), host.text_argument(state, 1)); !ejected {
        return host.fail(state, problem)
    }
    return 0
}

// (folder): how the config lays out the folder's listing: lines or grid.
@(private = "file")
listing_shape :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    folder, _ := filepath.clean(host.home_expand(host.text_argument(state, 1)), context.temp_allocator)
    return host.give(state, SHAPE_NAMES[folder_shape(&pearuser_of(state).configuration, folder)])
}

// (folder, shape): each (listing ...) form of the folder takes shape, in its place in the config;
// with none, one is added at the end. The folders under it with no form of their own follow it.
@(private = "file")
listing_set_shape :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    folder, _ := filepath.clean(host.home_expand(host.text_argument(state, 1)), context.temp_allocator)
    word := host.text_argument(state, 2)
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
    return host.give(state, folders)
}

// (folder): a (bookmark :path ...) form at the end of the config.
@(private = "file")
bookmarks_add :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    form := bookmark_form(host.folder_argument(state, 1))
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
    folder, _ := filepath.clean(host.home_expand(host.text_argument(state, 1)), context.temp_allocator)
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
    order := host.texts_argument(state, 1)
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
    return host.give(state, pearuser_of(state).sidebar_shown)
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
    return host.give(state, pearuser_of(state).pane == .Sidebar)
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
    return host.give(state, pearuser_of(state).preview_shown)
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

// (line): the command line opens holding line and a space, for what comes next.
@(private = "file")
command_line_stage :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    pearuser := pearuser_of(state)
    field_open(pearuser, &pearuser.command_line, strings.concatenate({host.text_argument(state, 1), " "}, context.temp_allocator))
    return 0
}

// (paths): the file dialog's answer.
@(private = "file")
request_answer_primitive :: proc "c" (state: ^lua.State) -> c.int {
    context = host.lua_context()
    if problem, answered := request_answer(pearuser_of(state), host.texts_argument(state, 1)); !answered {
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
    return host.give(state, said)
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

// The host's hooks for Lua's numbers: 0 the workspace terminal, a tab by its place from 1.

shown_hook :: proc(host: ^host.Host) -> int {
    return tab_number(pearuser_from(host).shown)
}

text_at_hook :: proc(host: ^host.Host, number: int) -> (shown: ^text.Text, ok: bool) {
    pearuser := pearuser_from(host)
    if number < 1 || number > len(pearuser.tabs) {
        return
    }
    return tab_text(&pearuser.tabs[number - 1])
}

// A renaming listing's names, else the tab's text.
edited_at_hook :: proc(host: ^host.Host, number: int) -> (edited: []text.Text, ok: bool) {
    pearuser := pearuser_from(host)
    if number < 1 || number > len(pearuser.tabs) {
        return
    }
    tab := &pearuser.tabs[number - 1]
    if shown, is_listing := &tab.body.(listing.Listing); is_listing {
        if names, renaming := listing.renaming_texts(shown); renaming {
            return names, true
        }
    }
    shown := tab_text(tab) or_return
    return ([^]text.Text)(shown)[:1], true
}
