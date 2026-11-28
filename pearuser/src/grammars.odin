package pearuser

import "core:fmt"
import "grammar"

// One build of a language at a time.
grammar_build :: proc(pearuser: ^Pearuser, language: grammar.Language) {
    for build in pearuser.grammar_builds {
        if build.language.name == language.name {
            say(pearuser, fmt.tprintf("%s is building already", language.name))
            return
        }
    }
    append(&pearuser.grammar_builds, grammar.build_start(language))
    say(pearuser, fmt.tprintf("building %s…", language.name))
}

// A grammar built is loaded once, to prove it loads.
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
        loaded, problem, ok := grammar.load(name)
        if !ok {
            say(pearuser, fmt.tprintf("built %s, but it does not load: %s", name, problem))
            continue
        }
        defer grammar.unload(&loaded)
        if _, has := loaded.highlights.?; !has {
            say(pearuser, fmt.tprintf("built %s; its repository has no highlights.scm, so it gives no colors", name))
            continue
        }
        say(pearuser, fmt.tprintf("built %s", name))
    }
}
