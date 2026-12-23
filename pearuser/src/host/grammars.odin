// The grammars popup, shaped and placed as ctrl+f's: a query, then every language it matches, a *
// on the built ones. Enter builds the one under the cursor and the popup stays; escape closes it.
package host

import "core:fmt"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../grammar"

GRAMMARS_QUERY_BYTES :: 64
GRAMMARS_NAME_COLUMNS :: 16

Grammars :: struct {
    query:     [GRAMMARS_QUERY_BYTES]u8,
    length:    int,
    searched:  ui.Fixed_Text(GRAMMARS_QUERY_BYTES),  // the query matching is of
    languages: []grammar.Language,
    built:     []bool,  // by languages' index, as last read
    matching:  []int,  // into languages
    list:      ui.List,
}

// What the popup's rows are drawn from.
@(private = "file")
Grammars_Rows :: struct {
    grammars: ^Grammars,
    builds:   []^grammar.Build,
    columns:  int,  // an item's
}

// No popup is up. It opens with the shown text's language when that has no grammar yet.
grammars_open :: proc(host: ^Host) {
    grammars := new(Grammars)
    grammars.languages = grammar.languages_read()
    grammars.built = make([]bool, len(grammars.languages))
    grammars_built_read(grammars)
    if shown, has_text := host.hooks.text_at(host, host.hooks.shown(host)); has_text {
        if language, known := grammar.language_for_path(ui.path_string(&shown.path)); known && !grammar.built(language) {
            grammars.length = copy(grammars.query[:], language.name)
        }
    }
    grammars_search(grammars)
    host.grammars = grammars
}

grammars_draw :: proc(host: ^Host, area: mu.Rect) {
    grammars := host.grammars
    if grammars == nil {
        return
    }
    ctx := host.ctx
    presses := ui.navigation_presses(host)
    rect := side_rect(area)
    rows := max(rect.h - 4, 1)  // the margins, the query and the count
    ui.popup_begin_at(host, "grammars", rect)
    mu.layout_row(ctx, {-1}, 1)
    mu.set_focus(ctx, mu.get_id(ctx, uintptr(&grammars.query[0])))
    entered := .SUBMIT in mu.textbox(ctx, grammars.query[:], &grammars.length)
    if string(grammars.query[:grammars.length]) != ui.fixed_string(&grammars.searched) {
        grammars_search(grammars)
    }
    grammars.list.keys = .Never
    grammars.list.cursor = clamp(grammars.list.cursor + presses[.DOWN] - presses[.UP], 0, max(len(grammars.matching) - 1, 0))
    ui.list_follow(&grammars.list, int(rows))
    mu.layout_row(ctx, {-1}, rows)
    drawn := Grammars_Rows{grammars, slots_used(&host.grammar_builds), int(rect.w) - 3}  // the popup's margins and the list's scrollbar
    chosen := .SUBMIT in ui.list(host, &grammars.list, len(grammars.matching), drawn, grammars_row)
    built := 0
    for each in grammars.built {
        built += int(each)
    }
    mu.layout_row(ctx, {-1}, 1)
    mu.label(ctx, fmt.tprintf("%d of %d built · enter builds", built, len(grammars.languages)))
    ui.popup_end(host)
    ui.input_take(host)
    switch {
    case (entered || chosen) && len(grammars.matching) > 0:
        grammar_build(host, grammars.languages[grammars.matching[grammars.list.cursor]])
    case presses[.ESCAPE] > 0:
        grammars_close(host)
    }
}

// Again when a build ends.
grammars_built_read :: proc(grammars: ^Grammars) {
    for language, index in grammars.languages {
        grammars.built[index] = grammar.built(language)
    }
}

@(private = "file")
grammars_search :: proc(grammars: ^Grammars) {
    query := string(grammars.query[:grammars.length])
    delete(grammars.matching)
    grammars.matching = grammar.languages_matching(grammars.languages, query)
    ui.fixed_set(&grammars.searched, query)
    grammars.list.cursor, grammars.list.scroll = 0, 0
}

@(private = "file")
grammars_close :: proc(host: ^Host) {
    grammars := host.grammars
    host.grammars = nil
    delete(grammars.languages)
    delete(grammars.built)
    delete(grammars.matching)
    delete(grammars.list.selected)
    free(grammars)
}

@(private = "file")
grammars_row :: proc(app: ^ui.App, rows: Grammars_Rows, index: int) -> ui.Item {
    language_index := rows.grammars.matching[index]
    language := rows.grammars.languages[language_index]
    after := language.extensions
    for build in rows.builds {
        if build.language.grammar == language.grammar {
            after = "building…"
        }
    }
    mark := rows.grammars.built[language_index] ? "*" : " "
    return {label = ui.label_cut(fmt.tprintf("%s %-*s  %s", mark, GRAMMARS_NAME_COLUMNS, language.name, after), rows.columns)}
}
