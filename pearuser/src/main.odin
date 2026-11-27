// pearuser: files, text and images in tabs, one sc2 program. ws.md has the plan.
package pearuser

import "core:os"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
import lua "vendor:lua/5.4"
import "terminal"

SIDEBAR_COLUMNS :: 24

Pearuser :: struct {
    using app:     ui.App,
    configuration: Configuration,
    tabs:          [dynamic]Tab,
    shown:         Shown,
    t0:            terminal.Terminal,  // alt+0; its cwd is the workspace
    workspace:     string,
    sidebar:       Sidebar_Tab,
    path_bar:      Path_Bar,
    opening:       [dynamic]string,  // paths the next frame opens, once the config is read
    status:        strings.Builder,  // the bottom strip, while nothing is typed there
    command_line:  Command_Line,
    lua:           ^lua.State,  // pearline's functions
    waiting:       [dynamic]^Waiting,  // lines at a shell step
}

// What the area holds.
Shown :: union #no_nil {
    T0,
    Tab_Index,
}

T0 :: struct {}
Tab_Index :: distinct int  // into tabs

main :: proc() {
    pearuser := Pearuser{app = {app_id = "pearuser", config_path = "pearuser/pearuser.conf", frame = frame, config = config_read, config_built_in = BUILT_IN}}
    if len(os.args) == 2 && os.args[1] == "--install" do os.exit(install(&pearuser))
    if len(os.args) == 2 && os.args[1] == "--uninstall" do os.exit(uninstall())
    pearuser.lua = lua_start(&pearuser)
    pearuser.workspace = os.get_working_directory(context.allocator) or_else strings.clone("/")
    append(&pearuser.opening, ..os.args[1:])
    if len(os.args) == 1 {
        append(&pearuser.opening, pearuser.workspace)
    }
    os.exit(ui.run(&pearuser))
}

// The sidebar down the left, its title row beside the path bar. Right of it from the top: path
// bar, button row, tab row, the area. The bottom strip under both. Neighbouring bands differ in
// shade.
frame :: proc(app: ^ui.App) {
    pearuser := (^Pearuser)(app)
    ctx := pearuser.ctx
    waiting_take(pearuser)
    binds_take(pearuser)
    workspace_follow(pearuser)
    for path in pearuser.opening {
        tab_open(pearuser, path)
    }
    clear(&pearuser.opening)
    columns, rows := i32(pearuser.screen.columns), i32(pearuser.screen.rows)
    left := i32(SIDEBAR_COLUMNS)
    width := max(columns - left, 1)
    path := mu.Rect{left, 0, width, 1}
    buttons := mu.Rect{left, 1, width, 1}
    tabs := mu.Rect{left, 2, width, 1}
    area := mu.Rect{left, 3, width, max(rows - 4, 1)}
    strip := mu.Rect{0, rows - 1, columns, 1}
    band(pearuser, path, 2)
    band(pearuser, buttons, 1)
    band(pearuser, tabs, 2)
    band(pearuser, strip, 2)
    sidebar_draw(pearuser, {0, 0, left, rows - 1})
    path_bar_draw(pearuser, path)
    button_row(pearuser, buttons)
    tab_row_draw(pearuser, tabs)
    column_begin(ctx, area)
    area_draw(pearuser)
    mu.layout_end_column(ctx)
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
    case T0:
        terminal.draw(pearuser, &pearuser.t0)
    case Tab_Index:
        tab_draw(pearuser, &pearuser.tabs[index])
    }
}

// The status; the command line takes the strip while it is typed in.
bottom_strip_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    if pearuser.command_line.typing {
        command_line_draw(pearuser, rect)
        return
    }
    status := strings.to_string(pearuser.status)
    mu.draw_text(pearuser.ctx, nil, ui.label_cut(status, int(rect.w)), {rect.x, rect.y}, pearuser.ctx.style.colors[.TEXT])
}

// Puts message in the status line.
say :: proc(pearuser: ^Pearuser, message: string) {
    strings.builder_reset(&pearuser.status)
    strings.write_string(&pearuser.status, message)
}

// (hole button-row :tags pearuser :sev gap) the shown tab's view has no buttons; its actions are not drawn or run.
button_row :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
}
