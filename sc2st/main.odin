// The left slot: the clock and system rows, then every workspace and its windows.
// Workstream S in ../ws.md has the plan.
package sc2st

import "core:os"
import "core:sys/posix"
import "core:time"
import ui "../libsc2ui"
import mu "../vendor/microui"

Status :: struct {
    using app: ui.App,
    source:    Source,
}

main :: proc() {
    status := Status{app = {app_id = "sc2st", frame = frame}}
    source_open(&status.source)
    ui.reader_start(&status, clock_wait)
    os.exit(ui.run(&status))
}

frame :: proc(app: ^ui.App) {
    status := (^Status)(app)
    mu.layout_row(app.ctx, {-1})
    mu.label(app.ctx, clock_text())
    mu.label(app.ctx, source_read(&status.source) ? "kippsrv" : "no kippsrv")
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
