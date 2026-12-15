package pome

import ui "libs:libsc2ui/src"
import "pear:host"

// The first bind whose chord was pressed this tick runs its line once a press, repeats included;
// its keys go no further.
binds_take :: proc(pome: ^Pome) {
    for bind in pome.settings.binds {
        if bind_counts(pome, bind) && host.bind_run(pome, bind) {
            return
        }
    }
}

// The text takes what is typed: a chord without alt or ctrl counts only for a key that types no
// character, and never while the command line is typed in. The shell takes all but alt chords.
@(private = "file")
bind_counts :: proc(pome: ^Pome, bind: host.Bind) -> bool {
    if pome.view == .Terminal && !pome.command_line.typing {
        return .Alt in bind.chord.modifiers
    }
    if bind.chord.modifiers & {.Alt, .Ctrl} != {} {
        return true
    }
    return !pome.command_line.typing && !ui.key_is_character(bind.chord.scancode)
}
