package grammar

import "core:strings"
import "../helix"

// One of helix's languages.toml.
Language :: helix.Language

languages_read :: proc(allocator := context.allocator) -> []Language {
    return helix.languages(allocator)
}

// A part of its name, or one of its extensions whole: "rs" finds rust.
language_matches :: proc(language: Language, filter: string) -> bool {
    if strings.contains(language.name, filter) {
        return true
    }
    rest := language.extensions
    for extension in strings.split_iterator(&rest, ",") {
        if extension == filter {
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
