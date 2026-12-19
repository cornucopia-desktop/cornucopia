// The pearline pane, docked under the area while the command line is typed in; the two are one
// focus. It shows one run at a time: a line entered there, what it gave, then what it said.
package pome

import "core:fmt"
import "core:slice"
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
    starts:  [dynamic]int,  // each output row's first byte
    running: ^lua.State,  // until it ends
    done:    bool,
    top:     int,  // the first output row shown
    followed: int,  // the output row a result was last followed from; -1 for none
}

Pane :: struct {
    runs:     [RUNS_MAX]Run,
    count:    int,
    dropped:  int,  // runs past the cap, so a run's number is its own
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
        pane.dropped += 1
    }
    run := &pane.runs[pane.count]
    run^ = {line = strings.clone(typed), folder = ui.path_of(pome.hooks.folder(pome)), followed = -1}
    strings.builder_init(&run.output)
    append(&run.starts, 0)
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

// (hole pome-pane-output-cap :tags (perf pome) :sev polish) pane keeps full stdout and stderr across up to 16 runs with no memory cap; needs a truncation policy or config key.
// A line's last value: its run's output, else the status line.
pane_output :: proc(pome: ^Pome, line: ^lua.State, value: string) {
    run, is_run := pane_run_of(pome, line)
    if !is_run {
        host.say(pome, value)
        return
    }
    output_add(run, value)
}

// What the line said, its problem too, goes under its output.
pane_line_ended :: proc(pome: ^Pome, line: ^lua.State) {
    run, is_run := pane_run_of(pome, line)
    if !is_run {
        return
    }
    if said := host.message_text(pome); said != "" {
        output_add(run, said)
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

// The shown run in rect: a header row, then its output rows.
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
    if mu.mouse_over(ctx, pane.rect) {
        run.top = clamp(run.top + int(ctx.scroll_delta.y) * 3 / 8, 0, max(row_count(run) - 1, 0))
        ctx.scroll_delta.y = 0
    }
    mu.push_clip_rect(ctx, pane.rect)
    defer mu.pop_clip_rect(ctx)
    for row, index in rows_visible(pane) {
        mu.draw_text(ctx, nil, row, {pane.rect.x, pane.rect.y + i32(index)}, ctx.style.colors[.TEXT])
    }
}

// The shown run's rows drawn into the found links.
pane_links_scan :: proc(pome: ^Pome) {
    pane := &pome.pane
    for row, index in rows_visible(pane) {
        runes := utf8.string_to_runes(row, context.temp_allocator)
        links_add(pome, {int(pane.rect.y) + index, int(pane.rect.x)}, runes, text.cell_starts(runes), 0)
    }
}

// The leftmost link on the shown run's nearest output row with one, step rows on from the one last
// followed (from either end at first), its target resolved; that row is followed now.
pane_next :: proc(pome: ^Pome, step: int) -> (target: string, kind: links.Kind, ok: bool) {
    pane := &pome.pane
    if pane.count == 0 {
        return
    }
    run := &pane.runs[pane.shown]
    rows := row_count(run)
    row := run.followed
    if row < 0 {
        row = step > 0 ? -1 : rows
    }
    found := new(links.Found, context.temp_allocator)
    for row += step; row >= 0 && row < rows; row += step {
        runes := utf8.string_to_runes(row_shown(run, row), context.temp_allocator)
        links.scan(found, row, runes, text.cell_starts(runes), 0)
        if found.count > 0 {
            run.followed = row
            link := &found.links[0]
            target = links.target(link)
            if link.kind != .Url {
                target = host.path_resolve(target, ui.path_string(&run.folder))
            }
            return target, link.kind, true
        }
    }
    return
}

// A lit link in the pane followed: alt+n and alt+p go on from its row.
pane_followed_from :: proc(pome: ^Pome, link: ^links.Link) {
    pane := &pome.pane
    row := i32(link.at.row)
    if pane.count > 0 && row >= pane.rect.y && row < pane.rect.y + pane.rect.h {
        pane.runs[pane.shown].followed = pane.runs[pane.shown].top + int(row - pane.rect.y)
    }
}

// text and a line break onto run's output.
@(private = "file")
output_add :: proc(run: ^Run, text: string) {
    from := strings.builder_len(run.output)
    strings.write_string(&run.output, text)
    strings.write_byte(&run.output, '\n')
    for character, index in run.output.buf[from:] {
        if character == '\n' {
            append(&run.starts, from + index + 1)
        }
    }
}

// The output less its trailing blanks, which no row shows.
@(private = "file")
output_shown :: proc(run: ^Run) -> string {
    return strings.trim_right_space(strings.to_string(run.output))
}

@(private = "file")
row_count :: proc(run: ^Run) -> int {
    count, _ := slice.binary_search(run.starts[:], len(output_shown(run)) + 1)
    return count
}

// One output row as drawn, its tabs as spaces. Temp-allocated.
@(private = "file")
row_shown :: proc(run: ^Run, row: int) -> string {
    output := output_shown(run)
    end := row + 1 < len(run.starts) ? min(run.starts[row + 1] - 1, len(output)) : len(output)
    shown, _ := strings.replace_all(strings.trim_suffix(output[run.starts[row]:end], "\r"), "\t", "    ", context.temp_allocator)
    return shown
}

// The shown run's rows that fit in the pane. Temp-allocated.
@(private = "file")
rows_visible :: proc(pane: ^Pane) -> []string {
    if pane.count == 0 {
        return nil
    }
    run := &pane.runs[pane.shown]
    rows := make([]string, clamp(row_count(run) - run.top, 0, int(pane.rect.h)), context.temp_allocator)
    for &row, index in rows {
        row = row_shown(run, run.top + index)
    }
    return rows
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
    delete(run.starts)
}
