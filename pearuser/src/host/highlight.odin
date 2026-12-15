// Grammar builds, and coloring texts with what is built.
package host

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "../grammar"
import "../text"

// One build of a grammar at a time.
grammar_build :: proc(host: ^Host, language: grammar.Language) {
    for build in slots_used(&host.grammar_builds) {
        if build.language.grammar == language.grammar {
            say(host, fmt.tprintf("%s is building already", language.name))
            return
        }
    }
    build, taken := slot_take(&host.grammar_builds)
    if !taken {
        say(host, fmt.tprintf("%d grammars are building already", JOBS_MAX))
        return
    }
    grammar.build_start(build, language)
    say(host, fmt.tprintf("building %s…", language.name))
}

// A text of a language whose grammar is built is colored by it.
highlight_start :: proc(host: ^Host, shown: ^text.Text) {
    path := ui.path_string(&shown.path)
    language, known := grammar.language_for_path(path)
    if !known {
        return
    }
    if !os.exists(grammar.library_path(language.grammar)) {
        // (hole grammar-installer :tags (pearuser pome) :sev gap) grammars build only from pearuser's grammar tab; pome has no way, and pearuser's wants redoing.
        say(host, fmt.tprintf("build %s in the grammar tab to color %s", language.name, filepath.base(path)))
        return
    }
    if problem, colored := text.highlight(shown, language); !colored {
        say(host, problem)
    }
}

// A grammar built: every grammar is read again and the texts colored before, or of its language, are
// colored again, so a language it injects into colors too. Whether one ended.
grammar_builds_take :: proc(host: ^Host) -> (ended: bool) {
    for build in slots_used(&host.grammar_builds) {
        if !grammar.build_done(build) {
            continue
        }
        defer slot_give(&host.grammar_builds, build)
        ended = true
        name := build.language.name
        switch build.built {
        case .Failed:
            say(host, fmt.tprintf("cannot build %s: %s", name, grammar.build_problem(build)))
            continue
        case .Built_Old_Still_Loaded:
            say(host, fmt.tprintf("built %s; the build loaded before stays in use until %s starts again", name, host.name))
            continue
        case .Built:
            say(host, fmt.tprintf("built %s", name))
        }
        grammar.languages_reload()
        for shown in host.hooks.texts(host) {
            language, known := grammar.language_for_path(ui.path_string(&shown.path))
            if text.colored(shown) || known && language.grammar == build.language.grammar {
                highlight_start(host, shown)
            }
        }
    }
    return
}
