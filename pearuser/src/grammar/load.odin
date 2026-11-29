package grammar

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:strings"
import ts "../../vendor/odin-tree-sitter"

// A built grammar, opened.
Loaded :: struct {
    library:    dynlib.Library,
    language:   ts.Language,
    highlights: Maybe(ts.Query),  // none when its repository has no highlights.scm
}

// slopd's load_grammar: the library, its tree_sitter_NAME, the ABI checked, highlights.scm read.
load :: proc(grammar: string) -> (loaded: Loaded, problem: string, ok: bool) {
    path := library_path(grammar)
    library, opened := dynlib.load_library(path)
    if !opened {
        return {}, fmt.tprintf("cannot open %s: %s", path, dynlib.last_error()), false
    }
    entry, _ := strings.replace_all(fmt.tprintf("tree_sitter_%s", grammar), "-", "_", context.temp_allocator)
    symbol, found := dynlib.symbol_address(library, entry)
    if !found {
        dynlib.unload_library(library)
        return {}, fmt.tprintf("%s has no %s", path, entry), false
    }
    language := (proc "c" () -> ts.Language)(symbol)()
    if version := ts.language_abi_version(language); version < ts.MIN_COMPATIBLE_LANGUAGE_VERSION || version > ts.LANGUAGE_VERSION {
        dynlib.unload_library(library)
        return {}, fmt.tprintf("%s is ABI %d; tree-sitter reads %d to %d: build it again", grammar, version, ts.MIN_COMPATIBLE_LANGUAGE_VERSION, ts.LANGUAGE_VERSION), false
    }
    loaded = {library = library, language = language}
    highlights, has_highlights := highlights_path(grammar)
    if !has_highlights {
        return loaded, "", true
    }
    source, read := os.read_entire_file(highlights, context.temp_allocator)
    if read != nil {
        dynlib.unload_library(library)
        return {}, fmt.tprintf("cannot read %s: %s", highlights, os.error_string(read)), false
    }
    query, offset, query_problem := ts.query_new(language, string(source))
    if query_problem != .None {
        dynlib.unload_library(library)
        return {}, fmt.tprintf("%s's highlights.scm: %v at byte %d", grammar, query_problem, offset), false
    }
    loaded.highlights = query
    return loaded, "", true
}

unload :: proc(loaded: ^Loaded) {
    if query, has := loaded.highlights.?; has {
        ts.query_delete(query)
    }
    dynlib.unload_library(loaded.library)
}
