package grammar

import "core:strings"
import "core:sync"
import "core:thread"
import ui "libs:libsc2ui/src"
import "../helix"

// A grammar fetched and built by helix-loader on a thread of its own. Until done is set, only its
// thread touches built and problem.
Build :: struct {
    language: Language,
    built:    helix.Grammar_Build,
    problem:  string,  // only when it failed
    done:     bool,
}

// (hole job-slots) new(Build) per build, problem cloned; a pool slot with [PROBLEM_CAPACITY :: 512]u8, cut to fit.
build_start :: proc(language: Language) -> ^Build {
    build := new(Build)
    build.language = language
    thread.create_and_start_with_poly_data(build, proc(build: ^Build) {
        built, problem := helix.grammar_build(build.language.grammar)
        build.built, build.problem = built, strings.clone(problem)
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
