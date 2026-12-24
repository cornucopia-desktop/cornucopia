// pome's command line: one row, no list. Empty, or holding a line from history, up and down step
// through history. Else the candidates for the last word that start with it, best first by fff's
// matcher, then the ops that match it any other way: the one up and down have reached is ghosted
// after the caret, and tab puts it in. A word not yet begun has none.
package pome

import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "pear:fff"
import "pear:host"

// The line entered, kept in the history, for pome to run.
command_line_draw :: proc(pome: ^Pome, rect: mu.Rect) -> (typed: string, entered: bool) {
    field := &pome.command_line
    text := string(field.text[:field.length])
    presses := ui.navigation_presses(pome)
    step := presses[.DOWN] - presses[.UP]
    lines := pome.command_line_history[:]
    if text == "" || slice.contains(lines, text) {
        if step != 0 && len(lines) > 0 {
            ui.navigation_take(pome, .UP)
            ui.navigation_take(pome, .DOWN)
            history_step(pome, text, step)
        }
    } else if kept, ghosts := command_line_ghosts(pome, text); len(ghosts) > 0 {
        if step != 0 {
            ui.navigation_take(pome, .UP)
            ui.navigation_take(pome, .DOWN)
            pome.ghost = (pome.ghost + step) %% len(ghosts)
        }
        ghost := ghosts[pome.ghost]
        if presses[.TAB] > 0 {
            ui.navigation_take(pome, .TAB)
            host.field_set(pome, field, strings.concatenate({text[:len(kept)], ghost}, context.temp_allocator))
            text = string(field.text[:field.length])
        } else if pome.ctx.textbox_state.selection == {field.length, field.length} {
            at := mu.Vec2{rect.x + i32(ui.text_width(nil, text)), rect.y}
            mu.draw_text(pome.ctx, nil, ghost_label(text[len(kept):], ghost), at, ui.color(ui.palette(pome)[3]))  // base03
        }
    }
    typed, entered = host.field_draw(pome, field, rect)
    if !field.typing {
        host.completion_clear(&pome.command_line_completion)
    }
    if entered {
        host.command_line_history_add(pome, typed)
    }
    return
}

// The line step older (-1) or newer (1) than text in the history; past the newest, empty.
@(private = "file")
history_step :: proc(pome: ^Pome, text: string, step: int) {
    lines := pome.command_line_history[:]
    at := slice.linear_search(lines, text) or_else len(lines)
    at = clamp(at + step, 0, len(lines))
    host.field_set(pome, &pome.command_line, at == len(lines) ? "" : lines[at])
}

// The rest of a ghost that starts with query; else the whole of it, after an arrow.
@(private = "file")
ghost_label :: proc(query, ghost: string) -> string {
    if strings.has_prefix(ghost, query) {
        return ghost[len(query):]
    }
    return strings.concatenate({" → ", ghost}, context.temp_allocator)
}

// What the last word's candidates put in place of what is typed of them, best first: those that
// start with it, then, unless it is an op's whole name, the other ops that match; kept is the text
// before them. Matched again only when text or the candidates change, and valid until then.
command_line_ghosts :: proc(pome: ^Pome, text: string) -> (kept: string, ghosts: []string) {
    word_start := strings.last_index_byte(text, ' ') + 1
    source := pome.command_line_completion.source
    if !host.command_line_completion_fill(pome, text, word_start) {
        return
    }
    word := text[word_start:]
    query := word[strings.last_index_byte(word, '/') + 1:]
    if query == "" {
        return
    }
    kept = text[:len(text) - len(query)]
    if text == ui.fixed_string(&pome.ghost_for) && source == pome.command_line_completion.source {
        return kept, pome.ghosts[:]
    }
    ui.fixed_set(&pome.ghost_for, text)
    pome.ghost = 0
    strings_clear(&pome.ghosts)
    candidates := pome.command_line_completion.candidates[:]
    texts := make([]string, len(candidates), context.temp_allocator)
    for candidate, index in candidates {
        texts[index] = candidate.text
    }
    names, _ := pome.command_line_completion.source.(host.Completed_Names)
    is_whole_op := false
    others := make([dynamic]string, context.temp_allocator)
    for index in fff.fuzzy(query, texts, len(texts)) {
        candidate := candidates[index]
        is_op := candidate.kind == .Name && names == .Ops_And_Programs
        switch {
        case candidate.text == query:
            is_whole_op ||= is_op
        case strings.has_prefix(candidate.text, query):
            append(&pome.ghosts, strings.clone(host.completion_text(candidate)))
        case is_op:
            append(&others, host.completion_text(candidate))
        }
    }
    if !is_whole_op {
        for other in others {
            append(&pome.ghosts, strings.clone(other))
        }
    }
    return kept, pome.ghosts[:]
}
