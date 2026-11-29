package grammar

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "figlibs:libsc2ui/src"
import "../helix"

// A grammar fetched and built by helix-loader on a thread of its own. Until done is set, only its
// thread touches problem and ok.
Build :: struct {
    language: Language,
    problem:  string,
    ok:       bool,
    done:     bool,
}

build_start :: proc(language: Language) -> ^Build {
    build := new(Build)
    build.language = language
    thread.create_and_start_with_poly_data(build, proc(build: ^Build) {
        problem, ok := helix.grammar_build(build.language.grammar)
        build.problem, build.ok = strings.clone(problem), ok
        free_all(context.temp_allocator)
        sync.atomic_store(&build.done, true)
        ui.wake()
    }, self_cleanup = true)
    return build
}

build_done :: proc(build: ^Build) -> bool {
    return sync.atomic_load(&build.done)
}

build_free :: proc(build: ^Build) {
    delete(build.problem)
    free(build)
}

// Temp-allocated.
library_path :: proc(grammar: string) -> string {
    return helix.grammar_library(grammar)
}

// The grammar's queries/highlights.scm, else its repository's when it is in a subfolder; none
// before it is fetched. Temp-allocated.
highlights_path :: proc(grammar: string) -> (path: string, ok: bool) {
    folder := helix.grammar_source(grammar) or_return
    for each in ([]string{folder, filepath.dir(folder)}) {
        path = fmt.tprintf("%s/queries/highlights.scm", each)
        if os.exists(path) {
            return path, true
        }
    }
    return
}
