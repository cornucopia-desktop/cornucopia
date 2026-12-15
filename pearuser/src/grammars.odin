package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "grammar"
import "text"
import "host"

// One build of a grammar at a time.
grammar_build :: proc(pearuser: ^Pearuser, language: grammar.Language) {
    for build in host.slots_used(&pearuser.grammar_builds) {
        if build.language.grammar == language.grammar {
            host.say(pearuser, fmt.tprintf("%s is building already", language.name))
            return
        }
    }
    build, taken := host.slot_take(&pearuser.grammar_builds)
    if !taken {
        host.say(pearuser, fmt.tprintf("%d grammars are building already", host.JOBS_MAX))
        return
    }
    grammar.build_start(build, language)
    host.say(pearuser, fmt.tprintf("building %s…", language.name))
}

// A text of a language whose grammar is built is colored by it.
// (hole host-highlight :tags (extract pearuser pome) :sev gap) highlight_start and the grammar builds take ^Pearuser only to say and to walk tabs; the host holds the builds and walks texts through an app hook.
highlight_start :: proc(pearuser: ^Pearuser, shown: ^text.Text) {
    path := ui.path_string(&shown.path)
    language, known := grammar.language_for_path(path)
    if !known {
        return
    }
    if !os.exists(grammar.library_path(language.grammar)) {
        host.say(pearuser, fmt.tprintf("build %s in the grammar tab to color %s", language.name, filepath.base(path)))
        return
    }
    if problem, colored := text.highlight(shown, language); !colored {
        host.say(pearuser, problem)
    }
}

// A grammar built: every grammar is read again and the texts colored before, or of its language, are
// colored again, so a language it injects into colors too.
grammar_builds_take :: proc(pearuser: ^Pearuser) {
    for build in host.slots_used(&pearuser.grammar_builds) {
        if !grammar.build_done(build) {
            continue
        }
        defer host.slot_give(&pearuser.grammar_builds, build)
        for &tab in pearuser.tabs {
            if shown, is_grammar := &tab.body.(grammar.Grammar); is_grammar {
                grammar.built_read(shown)
            }
        }
        name := build.language.name
        switch build.built {
        case .Failed:
            host.say(pearuser, fmt.tprintf("cannot build %s: %s", name, grammar.build_problem(build)))
            continue
        case .Built_Old_Still_Loaded:
            host.say(pearuser, fmt.tprintf("built %s; the build loaded before stays in use until pearuser starts again", name))
            continue
        case .Built:
            host.say(pearuser, fmt.tprintf("built %s", name))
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
