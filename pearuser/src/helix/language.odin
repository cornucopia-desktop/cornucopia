// helix's languages (its languages.toml, merged with the user's) and its grammar fetch and build.
// Grammars are built into ~/.config/helix/runtime, shared with an installed helix.
package helix

import "core:strings"

foreign import rust_util_deps {"../../rust-util-deps/target/release/libpearuser_rust_util_deps.a", "system:z", "system:gcc_s", "system:util", "system:rt"}

Grammar_Build :: enum i32 {
    Failed,
    Built,
    Built_Old_Still_Loaded,  // a library once loaded is never unloaded: the new build loads at the next start
}

// Its strings live as long as pearuser.
Language :: struct {
    name:       string,
    grammar:    string,
    extensions: string,  // comma-separated, no leading period
}

@(private)
C_Language :: struct {
    name, grammar, extensions: C_Text,
}

@(private, default_calling_convention = "c")
foreign rust_util_deps {
    helix_language_count :: proc() -> uint ---
    helix_language :: proc(index: uint) -> C_Language ---
    helix_language_for_path :: proc(path: cstring, index: ^uint) -> bool ---
    helix_grammar_library :: proc(grammar: cstring) -> cstring ---
    helix_grammar_build :: proc(grammar: cstring, problem: ^cstring) -> Grammar_Build ---
    helix_languages_reload :: proc() ---
    helix_grammars_folder :: proc() -> cstring ---
    helix_string_free :: proc(text: cstring) ---
}

@(private)
language_at :: proc(index: uint) -> Language {
    given := helix_language(index)
    return {string(given.name.pointer[:given.name.length]), string(given.grammar.pointer[:given.grammar.length]), string(given.extensions.pointer[:given.extensions.length])}
}

// Freed by helix_string_free. Temp-allocated.
@(private)
string_taken :: proc(text: cstring) -> string {
    defer helix_string_free(text)
    return strings.clone(string(text), context.temp_allocator)
}

// In languages.toml's order.
languages :: proc(allocator := context.allocator) -> []Language {
    found := make([]Language, helix_language_count(), allocator)
    for &language, index in found {
        language = language_at(uint(index))
    }
    return found
}

// By helix's file-types.
language_for_path :: proc(path: string) -> (language: Language, ok: bool) {
    index: uint
    if !helix_language_for_path(strings.clone_to_cstring(path, context.temp_allocator), &index) {
        return
    }
    return language_at(index), true
}

// Where it is, or is built to. Temp-allocated.
grammar_library :: proc(grammar: string) -> string {
    return string_taken(helix_grammar_library(strings.clone_to_cstring(grammar, context.temp_allocator)))
}

// Fetched at languages.toml's revision and built, each only when out of date. Blocks. The problem
// only when it failed; temp-allocated.
grammar_build :: proc(grammar: string) -> (built: Grammar_Build, problem: string) {
    said: cstring
    built = helix_grammar_build(strings.clone_to_cstring(grammar, context.temp_allocator), &said)
    if built == .Failed {
        problem = string_taken(said)
    }
    return
}

// Each grammar is read again: one built since now colors, injected ones too. Syntaxes started
// before are started again after.
languages_reload :: proc() {
    helix_languages_reload()
}

// Where grammars are built into. Temp-allocated.
grammars_folder :: proc() -> string {
    return string_taken(helix_grammars_folder())
}
