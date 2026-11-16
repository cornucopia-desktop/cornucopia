// The left slot: the clock and system rows, then every workspace and its windows.
// Workstream S in ../ws.md has the plan.
package sc2st

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import kipp "../libkipp"
import ui "../libsc2ui"
import mu "../vendor/microui"

WORKSPACES :: 9
INDENT :: 2  // cells a window row sits in from its workspace

Status :: struct {
    using app: ui.App,
    source:    Source,
    facts:     Facts,
    buttons:   Buttons,
}

Window :: struct {
    workspace: int,
    position:  int,
    focused:   bool,
    app:       string,
    title:     string,
}

main :: proc() {
    status := Status{app = {app_id = "sc2st", frame = frame}}
    source_open(&status.source)
    buttons_open(&status.buttons)
    ui.reader_start(&status, clock_wait)
    os.exit(ui.run(&status))
}

frame :: proc(app: ^ui.App) {
    status := (^Status)(app)
    connected := source_take(&status.source, &status.facts)
    mu.layout_row(app.ctx, {-1})
    mu.label(app.ctx, clock_text())
    button_row(status)
    mu.layout_row(app.ctx, {-1})
    if !connected {
        mu.label(app.ctx, "no kippsrv")
        return
    }
    system_rows(status)
    mu.label(app.ctx, "")
    workspace_rows(status)
}

// (hole sc2st-system :tags sc2st :sev gap) no network, audio, battery, bluetooth or tray rows.
system_rows :: proc(status: ^Status) {
}

// The focused monitor's workspaces, all of them, each with its windows in `#` order beneath it.
// The selected workspace and the focused window are lit.
workspace_rows :: proc(status: ^Status) {
    ctx := status.ctx
    facts := &status.facts
    monitor := fact_attribute(facts, "seat", "seat0", "mon")
    selected_tags, _, _ := strings.partition(fact_attribute(facts, "ws", monitor, "sel"), ",")
    selected := number(selected_tags)
    windows := monitor_windows(facts, monitor)
    for workspace in 1 ..= WORKSPACES {
        mu.push_id(ctx, uintptr(workspace))
        mu.layout_row(ctx, {-1})
        if .SUBMIT in ui.text_button(status, fmt.tprintf("@%d", workspace), workspace == selected) {
            source_step(&status.source, fmt.tprintf(":focus @%d", workspace))
        }
        for window in windows {
            if window.workspace != workspace {
                continue
            }
            mu.layout_row(ctx, {INDENT, -1})
            mu.layout_next(ctx)
            name := window.title != "" ? window.title : window.app
            if .SUBMIT in ui.text_button(status, fmt.tprintf("#%d %s", window.position, name), window.focused) {
                source_step(&status.source, fmt.tprintf(":focus @%d#%d", workspace, window.position))
            }
        }
        mu.pop_id(ctx)
    }
}

// The monitor's windows outside the slots, by workspace and then `#` position.
monitor_windows :: proc(facts: ^Facts, monitor: string) -> []Window {
    focused := fact_attribute(facts, "focus", monitor, "win")
    windows := make([dynamic]Window, context.temp_allocator)
    for key, attributes in facts {
        if !strings.has_prefix(key, "win\t") || kipp.attribute(attributes, "mon") != monitor {
            continue
        }
        workspace := number(kipp.attribute(attributes, "ws"))
        if workspace == 0 {
            continue
        }
        append(&windows, Window {
            workspace = workspace,
            position  = number(kipp.attribute(attributes, "pos")),
            focused   = key[len("win\t"):] == focused,
            app       = kipp.attribute(attributes, "app"),
            title     = kipp.attribute(attributes, "title"),
        })
    }
    slice.sort_by(windows[:], proc(first, second: Window) -> bool {
        if first.workspace != second.workspace {
            return first.workspace < second.workspace
        }
        return first.position < second.position
    })
    return windows[:]
}

number :: proc(text: string) -> int {
    value, _ := strconv.parse_int(text)
    return value
}

// On a reader thread: the tick at each minute turn, which an idle app would not have.
clock_wait :: proc(_: ^Status) -> bool {
    into_minute := time.Duration(time.time_to_unix_nano(time.now()) % i64(time.Minute))
    time.sleep(time.Minute - into_minute)
    return true
}

clock_text :: proc() -> string {
    now := posix.time(nil)
    local: posix.tm
    posix.localtime_r(&now, &local)
    buffer := make([]u8, 32, context.temp_allocator)
    length := posix.strftime(raw_data(buffer), len(buffer), "%H:%M  %a %d %b", &local)
    return string(buffer[:length])
}
