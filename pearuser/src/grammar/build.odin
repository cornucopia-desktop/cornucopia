package grammar

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import ui "figlibs:libsc2ui/src"

// A grammar fetched and built on a thread of its own, as slopd's grammar_install does it. Until
// done is set, only its thread touches problem and ok.
// (hole grammars-on-helix :tags editor :sev gap) grammars are fetched and built by slopd's code from slopd's registry, not by helix-loader from its languages.toml.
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
        problem, ok := install(build.language)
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

// ~/.local/share/pearuser/grammars. Temp-allocated.
grammars_folder :: proc() -> string {
    return fmt.tprintf("%s/pearuser/grammars", ui.data_home())
}

// Temp-allocated.
library_path :: proc(name: string) -> string {
    return fmt.tprintf("%s/%s.so", grammars_folder(), name)
}

// Temp-allocated.
highlights_path :: proc(name: string) -> string {
    return fmt.tprintf("%s/%s.scm", grammars_folder(), name)
}

// Built in a temp folder; the library and its highlights.scm are renamed into the grammars folder
// last, so a failed build leaves a built one as it was.
@(private = "file")
install :: proc(language: Language) -> (problem: string, ok: bool) {
    folder := grammars_folder()
    if made := os.make_directory_all(folder); made != nil && made != .Exist {
        return fmt.tprintf("cannot make %s: %s", folder, os.error_string(made)), false
    }
    work, work_problem := os.make_directory_temp("", "pearuser-grammar-*", context.temp_allocator)
    if work_problem != nil {
        return fmt.tprintf("cannot make a folder to build in: %s", os.error_string(work_problem)), false
    }
    defer os.remove_all(work)
    source := fmt.tprintf("%s/source", work)
    if fetch_problem, fetched := fetch(language, source); !fetched {
        return fetch_problem, false
    }
    root := source
    if subfolder, given := language.subfolder.?; given {
        root = fmt.tprintf("%s/%s", source, subfolder)
    }
    library := library_path(language.name)
    staged := fmt.tprintf("%s.new", library)
    if compile_problem, compiled := compile(fmt.tprintf("%s/src", root), work, staged); !compiled {
        os.remove(staged)
        return compile_problem, false
    }
    if renamed := os.rename(staged, library); renamed != nil {
        os.remove(staged)
        return fmt.tprintf("cannot put %s in place: %s", library, os.error_string(renamed)), false
    }
    return highlights_place(language.name, root, source)
}

// A shallow fetch of the revision, else a clone of the default branch.
@(private = "file")
fetch :: proc(language: Language, source: string) -> (problem: string, ok: bool) {
    revision, given := language.revision.?
    if !given {
        return run({"git", "clone", "-q", "--depth", "1", language.repository, source}, "")
    }
    if made := os.make_directory(source); made != nil {
        return fmt.tprintf("cannot make %s: %s", source, os.error_string(made)), false
    }
    steps := [][]string{
        {"git", "init", "-q"},
        {"git", "remote", "add", "origin", language.repository},
        {"git", "fetch", "-q", "--depth", "1", "origin", revision},
        {"git", "checkout", "-q", "FETCH_HEAD"},
    }
    for step in steps {
        if step_problem, ran := run(step, source); !ran {
            return step_problem, false
        }
    }
    return "", true
}

// parser.c and the external scanner, if any. A C++ scanner is linked by c++.
@(private = "file")
compile :: proc(src, work, library: string) -> (problem: string, ok: bool) {
    parser := fmt.tprintf("%s/parser.c", src)
    if !os.exists(parser) {
        return fmt.tprintf("no src/parser.c in %s", src), false
    }
    include := fmt.tprintf("-I%s", src)
    scanner_c := fmt.tprintf("%s/scanner.c", src)
    scanner_cc := fmt.tprintf("%s/scanner.cc", src)
    if os.exists(scanner_cc) {
        parser_object, scanner_object := fmt.tprintf("%s/parser.o", work), fmt.tprintf("%s/scanner.o", work)
        if parser_problem, built := run({"cc", "-c", "-O2", "-fPIC", include, parser, "-o", parser_object}, ""); !built {
            return parser_problem, false
        }
        if scanner_problem, built := run({"c++", "-c", "-O2", "-fPIC", include, scanner_cc, "-o", scanner_object}, ""); !built {
            return scanner_problem, false
        }
        return run({"c++", "-shared", parser_object, scanner_object, "-o", library}, "")
    }
    command := make([dynamic]string, context.temp_allocator)
    append(&command, "cc", "-shared", "-O2", "-fPIC", include, parser)
    if os.exists(scanner_c) {
        append(&command, scanner_c)
    }
    append(&command, "-o", library)
    return run(command[:], "")
}

// The grammar's queries/highlights.scm, else the repository's. With none, a stale one is removed.
@(private = "file")
highlights_place :: proc(name, root, source: string) -> (problem: string, ok: bool) {
    target := highlights_path(name)
    for folder in ([]string{root, source}) {
        found := fmt.tprintf("%s/queries/highlights.scm", folder)
        bytes, read := os.read_entire_file(found, context.temp_allocator)
        if read != nil {
            continue
        }
        staged := fmt.tprintf("%s.new", target)
        if written := os.write_entire_file(staged, bytes); written != nil {
            return fmt.tprintf("cannot write %s: %s", staged, os.error_string(written)), false
        }
        if renamed := os.rename(staged, target); renamed != nil {
            os.remove(staged)
            return fmt.tprintf("cannot put %s in place: %s", target, os.error_string(renamed)), false
        }
        return "", true
    }
    os.remove(target)
    return "", true
}

// Its output when it fails. Temp-allocated.
@(private = "file")
run :: proc(command: []string, folder: string) -> (problem: string, ok: bool) {
    state, output, errors, started := os.process_exec({command = command, working_dir = folder}, context.temp_allocator)
    if started != nil {
        return fmt.tprintf("%s does not start: %s", command[0], os.error_string(started)), false
    }
    if !state.exited || state.exit_code != 0 {
        said := strings.trim_space(fmt.tprintf("%s%s", string(output), string(errors)))
        return fmt.tprintf("%s failed: %s", strings.join(command[:min(len(command), 2)], " ", context.temp_allocator), said), false
    }
    return "", true
}
