// pearuser: files, text and images in tabs, one sc2 program. ws.md has the plan.
package pearuser

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import piece "libs:libpiece/src"
import ui "libs:libsc2ui/src"
import shapes "libs:libshapes/src"
import mu "../../vendor/microui"
import lua "vendor:lua/5.4"
import "archive"
import "conf"
import "dialog"
import "grammar"
import "helix"
import "image"
import "listing"
import "preview"
import "temp_folder"
import "terminal"
import "text"

SIDEBAR_COLUMNS :: 21  // places 8, a cell, workspace 11, the rule

Pearuser :: struct { // fat struct gang
    using app:         ui.App,
    configuration:     Configuration,
    // (hole tabs-fixed :tags (memory pearuser) :sev polish) tabs and tab_buttons are [dynamic]; [TABS_MAX :: 64] arrays and counts, tab_buttons refilled in place each frame.
    tabs:              [dynamic]Tab,
    tabs_numbered:     Tab_Number,  // the numbers given so far
    shown:             Shown,
    workspace_terminal_shown_last: time.Tick,
    workspace_terminal: terminal.Terminal,  // terminal 1, pinned; its cwd is the workspace
    workspace:         ui.Path,
    sidebar:           Sidebar_Tab,
    pane:              Pane,  // which takes the keys when no field or popup has them
    places:            ui.List,  // the sidebar's places
    place_moving:      Maybe(int),  // the bookmark a press holds, into the bookmarks, for moving among them
    workspace_tree:    listing.Tree,  // the sidebar's
    path_bar:          Path_Bar,
    preview:           preview.Preview,
    preview_shown:     bool,  // the panel right of the area
    sidebar_shown:     bool,  // below the corner, which stays
    opening:           [dynamic]string,  // paths the next frame opens, once the config is read
    message:           Maybe(string),  // the bottom strip until the next key or click, over the shown tab's status
    command_line:      Field,  // the bottom strip, while typed in
    command_line_completion: Completion,
    command_line_history: [dynamic]string,  // the lines run, oldest first
    history_path:      Maybe(ui.Path),  // none when there is no home for it, or its file could not be read
    lua:               ^lua.State,  // where lines run
    waiting:           Slots(Waiting, JOBS_MAX),  // lines waiting on a run off the frame
    workspace_terminal_output: strings.Builder,  // lines' last output, until its terminal is at its prompt
    bash_check:        ui.Timer,  // due when bash from the command line has had its time
    drives:            Drives,  // in places
    archive_reads:     Slots(Archive_Read, JOBS_MAX),
    extractions:       Slots(archive.Extraction, JOBS_MAX),
    temp_folder:       Maybe(temp_folder.Temp_Folder),  // extractions go under it; removed at quit
    extracted:         [dynamic]string,  // an extraction's own folder each, removed once no tab is in it
    // (hole passwords-fixed :tags (memory pearuser ui) :sev polish) map clones archive and password, cloned again per run, zeroed on free; a [PASSWORDS_MAX :: 16]{archive: Path, secret: ui.Secret} table copied by value.
    passwords:         map[string]string,  // by archive, once given
    grammar_builds:    Slots(grammar.Build, JOBS_MAX),
    question:          Question,  // the popup, while one is up
    finder:            Maybe(Finder),  // fff's index, of the folder the last pick was from
    picker:            ^Picker,  // while a pick is asked
    find:              ^Find,  // while ctrl+f's popup is up
    language_servers:  ^helix.Language_Servers,
    places_asked:      Maybe(Places_Asked),
    formatting_asked:  Maybe(Formatting_Asked),
    edit_asked:        Maybe(Edit_Asked),
    tab_buttons:       [dynamic]Tab_Button,  // as last drawn, for a drag over the tab row
    area_drawn:        mu.Rect,  // as last drawn, for a drag over it
    drop_preference:   ui.Drop_Action,  // what a drop was last said to do, to tell the compositor's keys apart
    request:           Maybe(Request),  // the file dialog pearuser answers, when started with --answer
}

Pane :: enum {
    Area,
    Sidebar,
}

// What the area holds.
Shown :: union #no_nil {
    Workspace_Terminal,
    Tab_Index,
}

Workspace_Terminal :: struct {}
Tab_Index :: distinct int  // into tabs
Tab_Number :: distinct u64  // a tab's own, which no other tab is given
NOTICES :: #load("../build/NOTICES", cstring)  // tools/notices.sh writes it
README :: #load("../README.md", cstring)

// Too big for main's stack: its job pools are fixed.
@(private = "file")
instance: Pearuser

main :: proc() {
    piece.information_flags("pearuser", VERSION, NOTICES, README)
    pearuser := &instance
    pearuser.app = {app_id = "pearuser", config_path = "pearuser/pearuser.conf", frame = frame, config = config_read, config_built_in = BUILT_IN}
    if len(os.args) == 2 && os.args[1] == "--install" do os.exit(install(pearuser))
    if len(os.args) == 2 && os.args[1] == "--uninstall" do os.exit(uninstall())
    lua_start(pearuser)
    command_line_history_open(pearuser)
    ui.path_set(&pearuser.workspace, os.get_working_directory(context.temp_allocator) or_else "/")
    listing.tree_open(&pearuser.workspace_tree, ui.path_string(&pearuser.workspace))
    terminal.open(&pearuser.workspace_terminal, ui.path_string(&pearuser.workspace))
    if !ui.timer_open(&pearuser.bash_check) {
        say(pearuser, "no timer for bash runs, so a slow one does not show the workspace terminal by itself")
    }
    if folder, problem := temp_folder.make(); problem == nil {
        pearuser.temp_folder = folder
    } else {
        say(pearuser, fmt.tprintf("no temp folder, so nothing is extracted from archives: %s", os.error_string(problem)))
    }
    drives_start(pearuser)
    language_servers_start(pearuser)
    if len(os.args) == 3 && os.args[1] == "--answer" {
        ask, problem, found := dialog.read(os.args[2], kippsrv_socket())
        if !found {
            fmt.eprintln("pearuser:", problem)
            os.exit(1)
        }
        request_start(pearuser, ask)
    } else {
        append(&pearuser.opening, ..os.args[1:])
        if len(os.args) == 1 {
            append(&pearuser.opening, ui.path_string(&pearuser.workspace))
        }
    }
    code := ui.run(pearuser)
    helix.language_servers_stop(pearuser.language_servers)
    finder_close(pearuser)
    preview.close(&pearuser.preview)
    if folder, made := &pearuser.temp_folder.?; made {
        temp_folder.remove(folder)
    }
    os.exit(code)
}

// The corner left of the path bar, and the sidebar under it while shown. Right of them from the
// top: path bar, button row, tab row, the area, and the preview right of the area while shown.
// The bottom strip under all. Neighbouring bands differ in shade.
frame :: proc(app: ^ui.App) {
    pearuser := (^Pearuser)(app)
    ctx := pearuser.ctx
    if ui.non_modifier_key_pressed(pearuser) || ctx.mouse_pressed_bits != {} {
        message_clear(pearuser)  // a message stays until the next input
    }
    waiting_take(pearuser)
    workspace_terminal_output_take(pearuser)
    bash_check_take(pearuser)
    drives_take(pearuser)
    archive_reads_take(pearuser)
    extractions_take(pearuser)
    drops_take(pearuser)
    grammar_builds_take(pearuser)
    language_servers_take(pearuser)
    question_draw(pearuser)
    picker_draw(pearuser)
    find_popup_draw(pearuser)
    completion_keys_take(pearuser)
    binds_take(pearuser)
    shells_ended_take(pearuser)
    workspace_follow(pearuser)
    for path in pearuser.opening {
        tab_open(pearuser, path)
    }
    clear(&pearuser.opening)
    tab_shown_mark(pearuser)
    columns, rows := i32(pearuser.screen.columns), i32(pearuser.screen.rows)
    left := pearuser.sidebar_shown ? i32(SIDEBAR_COLUMNS) : 0
    width := max(columns - left, 1)
    path := mu.Rect{SIDEBAR_COLUMNS, 0, max(columns - SIDEBAR_COLUMNS, 1), 1}
    buttons := mu.Rect{left, 1, width, 1}
    tabs := mu.Rect{left, 2, width, 1}
    request_rows: i32 = request_row_shown(pearuser) ? 1 : 0
    area := mu.Rect{left, 3, width, max(rows - 4 - request_rows, 1)}
    preview_rect: mu.Rect
    if pearuser.preview_shown {
        area, preview_rect = preview_split(pearuser, area)
    }
    strip := mu.Rect{0, rows - 1, columns, 1}
    request_row := mu.Rect{0, rows - 2, columns, 1}
    if .LEFT in ctx.mouse_pressed_bits && ctx.mouse_pos.x >= left {
        pearuser.pane = .Area  // a click right of the sidebar
    }
    band(pearuser, path, 2)
    band(pearuser, buttons, 1)
    band(pearuser, tabs, 2)
    band(pearuser, strip, 2)
    if request_rows > 0 {
        band(pearuser, request_row, 1)
    }
    corner_draw(pearuser, {0, 0, SIDEBAR_COLUMNS, 1})
    if pearuser.sidebar_shown {
        sidebar_draw(pearuser, {0, 1, left, rows - 2 - request_rows})
    }
    path_bar_draw(pearuser, path)
    if hovered, is_hovered := button_row(pearuser, buttons).?; is_hovered {
        description := fmt.tprintf("%s  %s", hovered.name, hovered.description)
        mu.draw_text(ctx, nil, ui.label_cut(description, int(tabs.w) - 1), {tabs.x + 1, tabs.y}, ctx.style.colors[.TEXT])
    } else {
        tab_row_draw(pearuser, tabs)
    }
    pearuser.area_drawn = area
    ui.rule(pearuser, {area.x, area.y, area.w, 1}, ui.palette(pearuser)[3])
    column_begin(ctx, area)
    area_draw(pearuser)
    mu.layout_end_column(ctx)
    if pearuser.preview_shown {
        preview_draw(pearuser, preview_rect)  // after the area, which moves the cursor it shows
    }
    if request_rows > 0 {
        request_row_draw(pearuser, request_row)
    }
    bottom_strip_draw(pearuser, strip)
}

// rect filled with base16 slot shade.
band :: proc(pearuser: ^Pearuser, rect: mu.Rect, shade: int) {
    mu.draw_rect(pearuser.ctx, rect, ui.color(ui.palette(pearuser)[shade]))
}

// Lays out inside rect, until mu.layout_end_column.
column_begin :: proc(ctx: ^mu.Context, rect: mu.Rect) {
    mu.layout_set_next(ctx, rect, false)
    mu.layout_begin_column(ctx)
}

area_draw :: proc(pearuser: ^Pearuser) {
    switch index in pearuser.shown {
    case Workspace_Terminal:
        if bytes, refused := terminal.draw(pearuser, &pearuser.workspace_terminal); refused {
            paste_ask(pearuser, Workspace_Terminal{}, bytes)
        }
    case Tab_Index:
        tab_draw(pearuser, index)
    }
}

// A message, else the shown tab's status; the command line takes the strip while it is typed in.
bottom_strip_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    if pearuser.command_line.typing {
        command_line_draw(pearuser, rect)
        return
    }
    left := request_row_shown(pearuser) ? rect : request_filter_draw(pearuser, rect)  // a save's is on its row
    if percent, extracting := extraction_percent_shown(pearuser); extracting {
        progress_draw(pearuser, left, percent)
    }
    status := pearuser.message.? or_else shown_status(pearuser)
    mu.draw_text(pearuser.ctx, nil, ui.label_cut(status, int(left.w)), {left.x, left.y}, pearuser.ctx.style.colors[.TEXT])
}

PROGRESS_EIGHTHS := [7]string{"▏", "▎", "▍", "▌", "▋", "▊", "▉"}

// A bar under rect's text, percent of the way across, to an eighth of a cell.
@(private = "file")
progress_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect, percent: u8) {
    palette := ui.palette(pearuser)
    bar := ui.color(shapes.mix(palette[2], palette[0xD], 1, 2))
    eighths := int(rect.w) * 8 * int(percent) / 100
    cells := i32(eighths / 8)
    mu.draw_rect(pearuser.ctx, {rect.x, rect.y, cells, 1}, bar)
    if part := eighths % 8; part > 0 {
        mu.draw_text(pearuser.ctx, nil, PROGRESS_EIGHTHS[part - 1], {rect.x + cells, rect.y}, bar)
    }
}

// Puts message in the status line.
// (hole message-fixed :tags (memory pearuser) :sev polish) message cloned and freed per say; [MESSAGE_CAPACITY :: 512]u8 and a length, the strip being one row.
say :: proc(pearuser: ^Pearuser, message: string) {
    message_clear(pearuser)
    pearuser.message = strings.clone(message)
}

message_clear :: proc(pearuser: ^Pearuser) {
    if message, has := pearuser.message.?; has {
        delete(message)
    }
    pearuser.message = nil
}

// What the shown tab is: a listing's counts, a text's caret, an image's size, a terminal's folder.
// Temp-allocated.
shown_status :: proc(pearuser: ^Pearuser) -> string {
    index, is_tab := pearuser.shown.(Tab_Index)
    if !is_tab {
        return terminal.status(&pearuser.workspace_terminal)
    }
    switch &body in pearuser.tabs[index].body {
    case listing.Listing:
        return listing.status(&body)
    case text.Text:
        return text.status(&body)
    case Lua_Overlay:
        return text.status(&body.text)
    case image.Image:
        return image.status(&body)
    case terminal.Terminal:
        return terminal.status(&body)
    case grammar.Grammar, conf.Conf:
    }
    return ""
}

// The shown view's actions and separators, in config order. A click runs the action's line. The
// action under the mouse is given back.
button_row :: proc(pearuser: ^Pearuser, rect: mu.Rect) -> (hovered: Maybe(Action)) {
    ctx := pearuser.ctx
    view, has_view := shown_view(pearuser)
    if !has_view {
        return
    }
    left := rect.x
    for entry, index in pearuser.configuration.row {
        switch entry in entry {
        case Action:
            if entry.view != view {
                continue
            }
            glyph, _ := utf8.decode_rune_in_string(entry.glyph)
            button := mu.Rect{left, rect.y, 2, 1}
            if mu.mouse_over(ctx, button) {
                hovered = entry
            }
            mu.layout_set_next(ctx, button, false)
            mu.push_id(ctx, uintptr(index))
            if .SUBMIT in ui.glyph_button(pearuser, glyph) {
                line_start(pearuser, entry.line)
            }
            mu.pop_id(ctx)
            left += 3
        case Separator:
            if entry.view != view {
                continue
            }
            mu.draw_text(ctx, nil, "|", {left, rect.y}, ctx.style.colors[.TEXT])
            left += 2
        }
    }
    return
}
