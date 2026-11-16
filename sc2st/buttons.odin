package sc2st

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import forms "../libforms"
import ui "../libsc2ui"
import mu "../vendor/microui"

STATE_PERIOD :: 5 * time.Second

// buttons.conf: one (button ...) form each, in file order. sc2st only runs commands. :state makes
// a toggle, lit while that command exits 0; :system takes its glyph and light from kippsrv instead.
Button :: struct {
    icon:   rune,
    run:    string,
    state:  string,
    system: string,
    lit:    bool,  // a toggle's, written by the state reader
}

// The tick alone changes the list, and only under lock; the state reader copies what it runs.
Buttons :: struct {
    list:       [dynamic]Button,
    generation: int,  // one more each load, so a state answer for an older list is dropped
    loaded:     virtual.Arena,  // what the list's text points into
    watch:      ui.Watch,
    selected:   int,
    keyed:      bool,  // the arrows were used since the last escape or click, so the selection shows
    lock:       sync.Mutex,
    pressed:    [dynamic]string,  // toggle commands for the state reader; under lock
    wake:       sync.Sema,
}

buttons_open :: proc(buttons: ^Buttons) {
    buttons_load(buttons)
    ui.watch_open(&buttons.watch, filepath.dir(buttons_path()))
    ui.reader_start(buttons, buttons_wait)
}

@(private = "file")
buttons_path :: proc() -> string {
    path := ui.config_find("sc2st", "buttons.conf")
    return path != "" ? path : fmt.tprintf("%s/sc2st/buttons.conf", ui.config_home())
}

// From the tick: buttons.conf again, when its folder changed since the last take.
buttons_take :: proc(buttons: ^Buttons) {
    if ui.watch_take(&buttons.watch) {
        buttons_load(buttons)
    }
}

@(private = "file")
buttons_load :: proc(buttons: ^Buttons) {
    sync.guard(&buttons.lock)
    clear(&buttons.list)
    clear(&buttons.pressed)
    virtual.arena_free_all(&buttons.loaded)
    buttons.generation += 1
    sync.sema_post(&buttons.wake)
    path := ui.config_find("sc2st", "buttons.conf")
    if path == "" {
        return
    }
    found, problem, ok := forms.read_file(path, virtual.arena_allocator(&buttons.loaded))
    if !ok {
        fmt.eprintfln("sc2st: %s:%d: %s", path, problem.line, problem.message)
        return
    }
    for form in found {
        if forms.kind(form) != "button" {
            continue
        }
        icon, _ := utf8.decode_rune_in_string(forms.field_text(form, "icon"))
        append(&buttons.list, Button {
            icon   = icon,
            run    = forms.field_text(form, "run"),
            state  = forms.field_text(form, "state"),
            system = forms.field_text(form, "system"),
        })
    }
}

// On the state reader: runs the toggles pressed since, waiting for each, then asks every toggle.
buttons_wait :: proc(buttons: ^Buttons) -> bool {
    sync.sema_wait_with_timeout(&buttons.wake, STATE_PERIOD)
    sync.lock(&buttons.lock)
    generation := buttons.generation
    runs := make([]string, len(buttons.pressed), context.temp_allocator)
    for run, index in buttons.pressed {
        runs[index] = strings.clone(run, context.temp_allocator)
    }
    clear(&buttons.pressed)
    states := make([]string, len(buttons.list), context.temp_allocator)
    for button, index in buttons.list {
        states[index] = strings.clone(button.state, context.temp_allocator)
    }
    sync.unlock(&buttons.lock)

    for run in runs {
        ui.shell_wait(run)
    }
    lit := make([]bool, len(states), context.temp_allocator)
    for state, index in states {
        lit[index] = state != "" && ui.shell_wait(state)
    }
    sync.guard(&buttons.lock)
    if generation == buttons.generation {
        for &button, index in buttons.list {
            sync.atomic_store(&button.lit, lit[index])
        }
    }
    return true
}

buttons_press :: proc(buttons: ^Buttons, index: int) {
    button := buttons.list[index]
    if button.state == "" {
        ui.shell_detach(button.run)
        return
    }
    sync.guard(&buttons.lock)
    append(&buttons.pressed, button.run)
    sync.sema_post(&buttons.wake)
}

// Glyph buttons in rows as wide as the panel. Left and right pick, return runs, escape gives the
// keyboard back.
button_row :: proc(status: ^Status) {
    buttons := &status.buttons
    buttons_take(buttons)
    if len(buttons.list) == 0 {
        return
    }
    presses := ui.navigation_presses(status)
    buttons.keyed ||= presses[.LEFT] + presses[.RIGHT] > 0
    buttons.selected = clamp(buttons.selected + presses[.RIGHT] - presses[.LEFT], 0, len(buttons.list) - 1)
    if presses[.ENTER] > 0 {
        buttons_press(buttons, buttons.selected)
    }
    if presses[.ESCAPE] > 0 {
        buttons.keyed = false
        source_step(&status.source, ":focus #")
    }
    per_row := max(1, (int(status.screen.columns) + 1) / 3)  // 2 cells each, 1 between
    widths := make([]i32, per_row, context.temp_allocator)
    slice.fill(widths, 2)
    for button, index in buttons.list {
        if index % per_row == 0 {
            mu.layout_row(status.ctx, widths[:min(per_row, len(buttons.list) - index)])
        }
        icon, lit := button.icon, sync.atomic_load(&buttons.list[index].lit)
        if button.system != "" {
            icon, lit = system_look(&status.facts, button.system)
        }
        mu.push_id(status.ctx, uintptr(index))
        if .SUBMIT in ui.glyph_button(status, icon, lit, buttons.keyed && index == buttons.selected) {
            buttons.keyed = false
            buttons_press(buttons, index)
        }
        mu.pop_id(status.ctx)
    }
}
