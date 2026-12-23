package grammar

import "core:strings"
import "../helix"

// One of helix's languages.toml.
Language :: helix.Language

languages_read :: proc(allocator := context.allocator) -> []Language {
    return helix.languages(allocator)
}

// The indexes of those whose name or one of whose extensions is query, then of those whose name
// holds it; case does not count. "rs" finds rust first.
languages_matching :: proc(languages: []Language, query: string, allocator := context.allocator) -> []int {
    lowered := strings.to_lower(query, context.temp_allocator)
    whole := make([dynamic]int, allocator)
    part := make([dynamic]int, context.temp_allocator)
    for language, index in languages {
        if language_named(language, lowered) {
            append(&whole, index)
        } else if strings.contains(language.name, lowered) {
            append(&part, index)
        }
    }
    append(&whole, ..part[:])
    return whole[:]
}

@(private = "file")
language_named :: proc(language: Language, query: string) -> bool {
    if language.name == query {
        return true
    }
    rest := language.extensions
    for extension in strings.split_iterator(&rest, ",") {
        if extension == query {
            return true
        }
    }
    return false
}

language_for_path :: proc(path: string) -> (language: Language, ok: bool) {
    return helix.language_for_path(path)
}

// Each grammar is read again; texts colored before are started again after.
languages_reload :: proc() {
    helix.languages_reload()
}
