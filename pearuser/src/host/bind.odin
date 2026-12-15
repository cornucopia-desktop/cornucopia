// Binds: a chord that runs a line, where the app says it counts.
package host

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import forms "../../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"

Bind :: struct {
    keys:  string,  // as written
    chord: ui.Chord,
    scope: Bind_Scope,
    line:  string,
}

// Where a bind's chord counts: everywhere when key is empty, else where the app says word holds.
Bind_Scope :: struct {
    key, word: string,
}

// A (bind) field the app reads as a scope, and the words it takes.
Scope_Words :: struct {
    key:   cstring,
    words: []string,
}

// The (bind) forms of source; a form's scope is the first of scopes it has.
binds_read :: proc(source: ^forms.File, scopes: []Scope_Words) -> []Bind {
    binds := make([dynamic]Bind)
    forms_loop: for &form in forms_of(source, {"bind"}) {
        keys := string(forms.field_text(source, &form, "keys"))
        chord, chord_known := ui.chord_read(keys)
        if !chord_known {
            fmt.eprintfln("%s: no such chord %q, at line %d", filepath.base(os.args[0]), keys, form.line)
            continue
        }
        bind := Bind{keys = strings.clone(keys), chord = chord}
        for scope in scopes {
            if forms.field(source, &form, scope.key) == nil {
                continue
            }
            word := string(forms.field_text(source, &form, scope.key))
            if !word_known(word, scope.words) {
                continue forms_loop
            }
            bind.scope = {strings.clone(string(scope.key)), strings.clone(word)}
            break
        }
        bind.line = strings.clone(string(forms.field_text(source, &form, "line")))
        append(&binds, bind)
    }
    return binds[:]
}

// Runs its line once a press, repeats included, if its chord was pressed this tick; its keys go
// no further.
bind_run :: proc(host: ^Host, bind: Bind) -> bool {
    presses := ui.chord_presses(host, bind.chord)
    if presses == 0 {
        return false
    }
    ui.input_take(host)
    for _ in 0 ..< presses {
        line_start(host, bind.line)
    }
    return true
}

@(private = "file")
word_known :: proc(word: string, words: []string) -> bool {
    for each in words {
        if each == word {
            return true
        }
    }
    fmt.eprintfln("%s: no such choice %q", filepath.base(os.args[0]), word)
    return false
}
