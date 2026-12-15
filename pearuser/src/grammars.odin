package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "grammar"
import "text"

// One build of a grammar at a time.
grammar_build :: proc(pearuser: ^Pearuser, language: grammar.Language) {
    for build in slots_used(&pearuser.grammar_builds) {
        if build.language.grammar == language.grammar {
            say(pearuser, fmt.tprintf("%s is building already", language.name))
            return
        }
    }
    build, taken := slot_take(&pearuser.grammar_builds)
    if !taken {
        say(pearuser, fmt.tprintf("%d grammars are building already", JOBS_MAX))
        return
    }
    grammar.build_start(build, language)
    say(pearuser, fmt.tprintf("building %s…", language.name))
}

// A text of a language whose grammar is built is colored by it.
highlight_start :: proc(pearuser: ^Pearuser, shown: ^text.Text) {
    path := ui.path_string(&shown.path)
    language, known := grammar.language_for_path(path)
    if !known {
        return
    }
    if !os.exists(grammar.library_path(language.grammar)) {
        say(pearuser, fmt.tprintf("build %s in the grammar tab to color %s", language.name, filepath.base(path)))
        return
    }
    if problem, colored := text.highlight(shown, language); !colored {
        say(pearuser, problem)
    }
}

// A grammar built: every grammar is read again and the texts colored before, or of its language, are
// colored again, so a language it injects into colors too.
grammar_builds_take :: proc(pearuser: ^Pearuser) {
    for build in slots_used(&pearuser.grammar_builds) {
        if !grammar.build_done(build) {
            continue
        }
        defer slot_give(&pearuser.grammar_builds, build)
        for &tab in pearuser.tabs {
            if shown, is_grammar := &tab.body.(grammar.Grammar); is_grammar {
                grammar.built_read(shown)
            }
        }
        name := build.language.name
        switch build.built {
        case .Failed:
            say(pearuser, fmt.tprintf("cannot build %s: %s", name, grammar.build_problem(build)))
            continue
        case .Built_Old_Still_Loaded:
            say(pearuser, fmt.tprintf("built %s; the build loaded before stays in use until pearuser starts again", name))
            continue
        case .Built:
            say(pearuser, fmt.tprintf("built %s", name))
        }
        grammar.languages_reload()
        for shown in texts(pearuser) {
            language, known := grammar.language_for_path(ui.path_string(&shown.path))
            if text.colored(shown) || known && language.grammar == build.language.grammar {
                highlight_start(pearuser, shown)
            }
        }
    }
}

// Temp-allocated.
@(private = "file")
texts :: proc(pearuser: ^Pearuser) -> []^text.Text {
    found := make([dynamic]^text.Text, context.temp_allocator)
    for &tab in pearuser.tabs {
        if shown, is_text := tab_text(&tab); is_text {
            append(&found, shown)
        }
    }
    return found[:]
}
