// The pearline pane, docked under the area while the command line is typed in; the two are one
// focus. It shows one run at a time: a line entered there, what it gave, then what it said.
package pome

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import lua "vendor:lua/5.4"
import "pear:host"
import "pear:text"
import "links"

RUNS_MAX :: 16  // past it, the oldest is dropped

Run :: struct {
    line:    string,  // as entered
    folder:  ui.Path,  // where it ran; its links' relative paths start here
    output:  strings.Builder,
    running: ^lua.State,  // until it ends
    done:    bool,
    top:     int,  // the first output row shown
}

Pane :: struct {
    runs:     [RUNS_MAX]Run,
    count:    int,
    shown:    int,  // into runs
    starting: bool,  // a line ending now is the newest run's
    rect:     mu.Rect,  // its output rows at the last draw; empty while closed
}

// typed as a new run, shown.
pane_line_start :: proc(pome: ^Pome, typed: string) {
    pane := &pome.pane
    if pane.count == RUNS_MAX {
        run_free(&pane.runs[0])
        copy(pane.runs[:], pane.runs[1:])
        pane.count -= 1
    }
    run := &pane.runs[pane.count]
    run^ = {line = strings.clone(typed), folder = ui.path_of(pome.hooks.folder(pome))}
    strings.builder_init(&run.output)
    pane.shown = pane.count
    pane.count += 1
    pane.starting = true
    line := host.line_start(pome, typed)
    pane.starting = false
    if !run.done {
        run.running = line
    }
}

// The run line was started as, while it runs.
pane_run_of :: proc(pome: ^Pome, line: ^lua.State) -> (run: ^Run, ok: bool) {
    pane := &pome.pane
    if pane.starting {
        return &pane.runs[pane.count - 1], true
    }
    for &candidate in pane.runs[:pane.count] {
        if !candidate.done && candidate.running == line {
            return &candidate, true
        }
    }
    return
}

// A line's last value: its run's output, else the status line.
pane_output :: proc(pome: ^Pome, line: ^lua.State, value: string) {
    run, is_run := pane_run_of(pome, line)
    if !is_run {
        host.say(pome, value)
        return
    }
    strings.write_string(&run.output, value)
    strings.write_byte(&run.output, '\n')
}

// What the line said, its problem too, goes under its output.
pane_line_ended :: proc(pome: ^Pome, line: ^lua.State) {
    run, is_run := pane_run_of(pome, line)
    if !is_run {
        return
    }
    if said := host.message_text(pome); said != "" {
        strings.write_string(&run.output, said)
        strings.write_byte(&run.output, '\n')
    }
    run.done, run.running = true, nil
}

// The run before or after the shown one; false when there is none.
pane_step :: proc(pome: ^Pome, step: int) -> bool {
    pane := &pome.pane
    to := pane.shown + step
    if to < 0 || to >= pane.count {
        return false
    }
    pane.shown = to
    return true
}

// The shown run in rect: a header row, then its output rows, scanned for links.
pane_draw :: proc(pome: ^Pome, rect: mu.Rect) {
    ctx := pome.ctx
    pane := &pome.pane
    mu.draw_rect(ctx, {rect.x, rect.y, rect.w, 1}, ctx.style.colors[.TITLE_BG])
    pane.rect = {rect.x, rect.y + 1, rect.w, rect.h - 1}
    if pane.count == 0 {
        mu.draw_text(ctx, nil, "no runs yet", {rect.x, rect.y}, ctx.style.colors[.TITLE_TEXT])
        return
    }
    run := &pane.runs[pane.shown]
    state := run.done ? "" : " (running)"
    header := fmt.tprintf("run %d of %d%s: %s", pane.shown + 1, pane.count, state, run.line)
    mu.draw_text(ctx, nil, ui.label_cut(header, int(rect.w)), {rect.x, rect.y}, ctx.style.colors[.TITLE_TEXT])
    rows := strings.split_lines(strings.trim_right_space(strings.to_string(run.output)), context.temp_allocator)
    if mu.mouse_over(ctx, pane.rect) {
        run.top = clamp(run.top + int(ctx.scroll_delta.y) * 3 / 8, 0, max(len(rows) - 1, 0))
        ctx.scroll_delta.y = 0
    }
    mu.push_clip_rect(ctx, pane.rect)
    defer mu.pop_clip_rect(ctx)
    for row in 0 ..< int(pane.rect.h) {
        if run.top + row >= len(rows) {
            break
        }
        shown, _ := strings.replace_all(rows[run.top + row], "\t", "    ", context.temp_allocator)
        at := mu.Vec2{pane.rect.x, pane.rect.y + i32(row)}
        mu.draw_text(ctx, nil, shown, at, ctx.style.colors[.TEXT])
        runes := utf8.string_to_runes(shown, context.temp_allocator)
        links_add(pome, {int(at.y), int(at.x)}, runes, text.cell_starts(runes), 0)
    }
}

// target, a relative path from where the shown run ran when link is in the pane.
pane_target :: proc(pome: ^Pome, link: ^links.Link) -> string {
    target := links.target(link)
    pane := &pome.pane
    row := i32(link.at.row)
    if link.kind == .Url || row < pane.rect.y || row >= pane.rect.y + pane.rect.h {
        return target
    }
    return host.path_resolve(target, ui.path_string(&pane.runs[pane.shown].folder))
}

@(private = "file")
run_free :: proc(run: ^Run) {
    delete(run.line)
    strings.builder_destroy(&run.output)
}
