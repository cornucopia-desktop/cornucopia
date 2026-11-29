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
// (hole language-servers :tags editor :sev gap) no language server starts for a text of a known language: no diagnostics, completion or going to a definition (helix-lsp).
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

// A grammar built: every grammar is read again and the texts colored before, or of its language, are
// colored again, so a language it injects into colors too.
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
        switch build.built {
        case .Failed:
            say(pearuser, fmt.tprintf("cannot build %s: %s", name, build.problem))
            continue
        case .Built_Old_Still_Loaded:
            say(pearuser, fmt.tprintf("built %s; the build loaded before stays in use until pearuser starts again", name))
            continue
        case .Built:
            say(pearuser, fmt.tprintf("built %s", name))
        }
        grammar.languages_reload()
        for shown in texts(pearuser) {
            language, known := grammar.language_for_path(shown.path)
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
        #partial switch &body in tab.body {
        case text.Text:
            append(&found, &body)
        case Lua_Overlay:
            append(&found, &body.text)
        }
    }
    return found[:]
}
