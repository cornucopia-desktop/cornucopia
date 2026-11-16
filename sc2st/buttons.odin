package sc2st

import "core:fmt"
import "core:slice"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import forms "../libforms"
import ui "../libsc2ui"
import mu "../vendor/microui"

STATE_PERIOD :: 5 * time.Second

// buttons.conf: one (button :icon :run :state) form each, in file order. sc2st only runs commands.
Button :: struct {
    icon:  rune,
    run:   string,
    state: string,  // exits 0 while the toggle is on; "" for a plain button
    lit:   bool,    // written by the state reader
}

Buttons :: struct {
    list:     [dynamic]Button,
    selected: int,
    keyed:    bool,  // the arrows were used since the last escape or click, so the selection shows
    lock:     sync.Mutex,
    pressed:  [dynamic]int,  // toggles to run on the state reader; under lock
    wake:     sync.Sema,
}

// (hole buttons-reload :tags sc2st :sev polish) buttons.conf is read once, at start.
buttons_open :: proc(buttons: ^Buttons) {
    path := ui.config_find("sc2st", "buttons.conf")
    if path == "" {
        return
    }
    found, problem, ok := forms.read_file(path)
    if !ok {
        fmt.eprintfln("sc2st: %s:%d: %s", path, problem.line, problem.message)
        return
    }
    toggles := false
    for form in found {
        if forms.kind(form) != "button" {
            continue
        }
        icon, _ := utf8.decode_rune_in_string(forms.field_text(form, "icon"))
        button := Button{icon = icon, run = forms.field_text(form, "run"), state = forms.field_text(form, "state")}
        toggles ||= button.state != ""
        append(&buttons.list, button)
    }
    if toggles {
        sync.sema_post(&buttons.wake)
        ui.reader_start(buttons, buttons_wait)
    }
}

// On the state reader: runs the toggles pressed since, waiting for each, then asks every toggle.
buttons_wait :: proc(buttons: ^Buttons) -> bool {
    sync.sema_wait_with_timeout(&buttons.wake, STATE_PERIOD)
    sync.lock(&buttons.lock)
    pressed := slice.clone(buttons.pressed[:], context.temp_allocator)
    clear(&buttons.pressed)
    sync.unlock(&buttons.lock)
    for index in pressed {
        ui.shell_wait(buttons.list[index].run)
    }
    for &button in buttons.list {
        if button.state != "" {
            sync.atomic_store(&button.lit, ui.shell_wait(button.state))
        }
    }
    return true
}

buttons_press :: proc(buttons: ^Buttons, index: int) {
    if buttons.list[index].state == "" {
        ui.shell_detach(buttons.list[index].run)
        return
    }
    sync.guard(&buttons.lock)
    append(&buttons.pressed, index)
    sync.sema_post(&buttons.wake)
}

// One row of glyph buttons. Left and right pick, return runs, escape gives the keyboard back.
button_row :: proc(status: ^Status) {
    buttons := &status.buttons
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
    widths := make([]i32, len(buttons.list), context.temp_allocator)
    slice.fill(widths, 2)
    mu.layout_row(status.ctx, widths)
    for &button, index in buttons.list {
        mu.push_id(status.ctx, uintptr(index))
        if .SUBMIT in ui.glyph_button(status, button.icon, sync.atomic_load(&button.lit), buttons.keyed && index == buttons.selected) {
            buttons.keyed = false
            buttons_press(buttons, index)
        }
        mu.pop_id(status.ctx)
    }
}
