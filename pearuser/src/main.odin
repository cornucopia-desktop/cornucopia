// pearuser: files, text and images in tabs, one sc2 program. ws.md has the plan.
package pearuser

import "core:os"
import "core:strings"
import ui "../../libsc2ui/src"
import mu "../../vendor/microui"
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
    keys_take(pearuser)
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
    status := strings.to_string(pearuser.status)
    mu.draw_text(pearuser.ctx, nil, ui.label_cut(status, int(rect.w)), {rect.x, rect.y}, pearuser.ctx.style.colors[.TEXT])
}

// Puts message in the status line.
say :: proc(pearuser: ^Pearuser, message: string) {
    strings.builder_reset(&pearuser.status)
    strings.write_string(&pearuser.status, message)
}

// (hole button-row :tags pearuser :sev gap :needs (line-run)) the shown tab's view has no buttons; its actions are not drawn or run.
button_row :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
}

// Evdev's: 0 comes after 9.
DIGIT_SCANCODES := [10]int{11, 2, 3, 4, 5, 6, 7, 8, 9, 10}
L_SCANCODE :: 38

// alt+1..9 show tabs, alt+0 t0, alt+l locks or unlocks the shown tab; t0 has no lock.
keys_take :: proc(pearuser: ^Pearuser) {
    if .ALT not_in pearuser.ctx.key_down_bits {
        return
    }
    if ui.key_went_down(pearuser, DIGIT_SCANCODES[0]) {
        pearuser.shown = T0{}
    }
    for digit in 1 ..= min(9, len(pearuser.tabs)) {
        if ui.key_went_down(pearuser, DIGIT_SCANCODES[digit]) {
            pearuser.shown = Tab_Index(digit - 1)
        }
    }
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab && ui.key_went_down(pearuser, L_SCANCODE) {
        pearuser.tabs[index].locked = !pearuser.tabs[index].locked
    }
}

// (hole binds :tags pearuser :sev gap :needs (line-run)) a bind's chord runs nothing.
binds_take :: proc(pearuser: ^Pearuser) {
}

// A pearuser line or bash, as config says. Bash runs in t0; if t0 is still busy after 500ms, t0
// is shown.
// (hole command-line :tags pearuser :sev gap :needs (line-run)) the bottom strip takes no text; nothing reaches a line or t0.
command_line_run :: proc(pearuser: ^Pearuser, line: string) {
}
