// The grammar tab, the one tab with no path: every language, a * on the built ones. Typed text
// filters it; enter builds the language under the cursor.
package grammar

import "core:fmt"
import "core:os"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import mu "../../../vendor/microui"

NAME_COLUMNS :: 16

Grammar :: struct {
    languages: []Language,
    built:     [dynamic]bool,  // by languages' index, as last read
    filter:    strings.Builder,
    list:      ui.List,
}

open :: proc(grammar: ^Grammar) {
    grammar.languages = languages_read()
    resize(&grammar.built, len(grammar.languages))
    built_read(grammar)
}

close :: proc(grammar: ^Grammar) {
    delete(grammar.languages)
    delete(grammar.built)
    strings.builder_destroy(&grammar.filter)
    delete(grammar.list.selected)
}

// Again when a build ends.
built_read :: proc(grammar: ^Grammar) {
    for language, index in grammar.languages {
        grammar.built[index] = os.exists(library_path(language.grammar))
    }
}

@(private = "file")
Rows :: struct {
    grammar: ^Grammar,
    shown:   []int,  // into languages
    builds:  []^Build,
}

// It takes the keys while its list has focus or nothing has, except with alt held: those are
// pearuser's. What enter chose is given back.
draw :: proc(app: ^ui.App, grammar: ^Grammar, builds: []^Build) -> (chosen: Language, ok: bool) {
    ctx := app.ctx
    if ui.list_focused(app, &grammar.list) && .ALT not_in ctx.key_down_bits {
        filter_take(app, grammar)
    }
    filter := strings.to_string(grammar.filter)
    shown := make([dynamic]int, context.temp_allocator)
    for language, index in grammar.languages {
        if language_matches(language, filter) {
            append(&shown, index)
        }
    }
    built := 0
    for each in grammar.built {
        built += int(each)
    }
    head := fmt.tprintf("%d of %d built   type to filter, enter builds", built, len(grammar.languages))
    if filter != "" {
        head = fmt.tprintf("%d of %d built   %s   %d shown, escape clears", built, len(grammar.languages), filter, len(shown))
    }
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, head)
    mu.layout_row(ctx, {-1}, -1)
    rows := Rows{grammar, shown[:], builds}
    result := ui.list(app, &grammar.list, len(shown), &rows, proc(app: ^ui.App, rows: ^Rows, index: int) -> ui.Item {
        language_index := rows.shown[index]
        language := rows.grammar.languages[language_index]
        after := language.extensions
        for build in rows.builds {
            if build.language.grammar == language.grammar {
                after = "building…"
            }
        }
        return {label = fmt.tprintf("%s %-*s  %s", rows.grammar.built[language_index] ? "*" : " ", NAME_COLUMNS, language.name, after)}
    })
    if .SUBMIT in result && len(shown) > 0 {
        return grammar.languages[shown[grammar.list.cursor]], true
    }
    return
}

// Typed text goes on the filter; backspace takes a character off, escape all of it.
@(private = "file")
filter_take :: proc(app: ^ui.App, grammar: ^Grammar) {
    ctx := app.ctx
    before := strings.clone(strings.to_string(grammar.filter), context.temp_allocator)
    switch {
    case ui.navigation_presses(app)[.ESCAPE] > 0:
        strings.builder_reset(&grammar.filter)
    case .BACKSPACE in ctx.key_pressed_bits:
        strings.pop_rune(&grammar.filter)
    }
    strings.write_string(&grammar.filter, strings.trim_space(strings.to_string(ctx.text_input)))
    if strings.to_string(grammar.filter) != before {
        grammar.list.cursor, grammar.list.scroll = 0, 0
    }
}
