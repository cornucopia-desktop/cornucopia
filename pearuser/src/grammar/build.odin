package grammar

import "core:os"
import "core:sync"
import "core:thread"
import ui "libs:libsc2ui/src"
import "../helix"

PROBLEM_CAPACITY :: 512

// A grammar fetched and built by helix-loader on a thread of its own. Until done is set, only its
// thread touches built and problem.
Build :: struct {
    language:       Language,
    built:          helix.Grammar_Build,
    problem:        [PROBLEM_CAPACITY]u8,  // only when it failed; a longer one is cut
    problem_length: int,
    done:           bool,
}

// build is a zeroed slot, held until done.
build_start :: proc(build: ^Build, language: Language) {
    build.language = language
    thread.create_and_start_with_poly_data(build, proc(build: ^Build) {
        built, problem := helix.grammar_build(build.language.grammar)
        build.built = built
        build.problem_length = copy(build.problem[:], problem)
        free_all(context.temp_allocator)
        sync.atomic_store(&build.done, true)
        ui.wake()
    }, self_cleanup = true)
}

build_done :: proc(build: ^Build) -> bool {
    return sync.atomic_load(&build.done)
}

build_problem :: proc(build: ^Build) -> string {
    return string(build.problem[:build.problem_length])
}

built :: proc(language: Language) -> bool {
    return os.exists(helix.grammar_library(language.grammar))
}
