package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "grammar"
import "text"

// One build of a grammar at a time.
grammar_build :: proc(pearuser: ^Pearuser, language: grammar.Language) {
    for build in pearuser.grammar_builds {
        if build.language.grammar == language.grammar {
            say(pearuser, fmt.tprintf("%s is building already", language.name))
            return
        }
    }
    append(&pearuser.grammar_builds, grammar.build_start(language))
    say(pearuser, fmt.tprintf("building %s…", language.name))
}

// A text of a language whose grammar is built is colored by it.
highlight_start :: proc(pearuser: ^Pearuser, shown: ^text.Text) {
    language, known := grammar.language_for_path(shown.path)
    if !known {
        return
    }
    if !os.exists(grammar.library_path(language.grammar)) {
        say(pearuser, fmt.tprintf("build %s in the grammar tab to color %s", language.name, filepath.base(shown.path)))
        return
    }
    if problem, colored := text.highlight(shown, language); !colored {
        say(pearuser, problem)
    }
}

// A grammar built is loaded once, to prove it loads, then colors the open texts of its language.
grammar_builds_take :: proc(pearuser: ^Pearuser) {
    #reverse for build, index in pearuser.grammar_builds {
        if !grammar.build_done(build) {
            continue
        }
        ordered_remove(&pearuser.grammar_builds, index)
        defer grammar.build_free(build)
        for &tab in pearuser.tabs {
            if shown, is_grammar := &tab.body.(grammar.Grammar); is_grammar {
                grammar.built_read(shown)
            }
        }
        name := build.language.name
        if !build.ok {
            say(pearuser, fmt.tprintf("cannot build %s: %s", name, build.problem))
            continue
        }
        // dlopen gives back a library still open, not the one just built
        texts := texts_of_grammar(pearuser, build.language.grammar)
        for shown in texts {
            text.highlight_stop(shown)
        }
        loaded, problem, ok := grammar.load(build.language.grammar)
        if !ok {
            say(pearuser, fmt.tprintf("built %s, but it does not load: %s", name, problem))
            continue
        }
        _, has_highlights := loaded.highlights.?
        grammar.unload(&loaded)
        if !has_highlights {
            say(pearuser, fmt.tprintf("built %s; its repository has no highlights.scm, so it gives no colors", name))
            continue
        }
        say(pearuser, fmt.tprintf("built %s", name))
        for shown in texts {
            highlight_start(pearuser, shown)
        }
    }
}

// Temp-allocated.
@(private = "file")
texts_of_grammar :: proc(pearuser: ^Pearuser, name: string) -> []^text.Text {
    texts := make([dynamic]^text.Text, context.temp_allocator)
    for &tab in pearuser.tabs {
        shown: ^text.Text
        #partial switch &body in tab.body {
        case text.Text:
            shown = &body
        case Lua_Overlay:
            shown = &body.text
        case:
            continue
        }
        if language, known := grammar.language_for_path(shown.path); known && language.grammar == name {
            append(&texts, shown)
        }
    }
    return texts[:]
}
