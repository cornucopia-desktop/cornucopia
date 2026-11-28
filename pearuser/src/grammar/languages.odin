package grammar

import "core:path/filepath"
import "core:strings"

// One of the registry's, which tools/gen-languages.py writes from helix. Its strings are the
// registry's own text, built into the binary.
Language :: struct {
    name:       string,
    repository: string,
    revision:   Maybe(string),  // none tracks the default branch
    subfolder:  Maybe(string),  // where the grammar is in the repository; none is its root
    extensions: string,  // comma-separated, no leading period
}

@(private = "file")
REGISTRY :: #load("languages", string)

languages_read :: proc(allocator := context.allocator) -> [dynamic]Language {
    languages := make([dynamic]Language, allocator)
    rest := REGISTRY
    for line in strings.split_lines_iterator(&rest) {
        if line == "" || line[0] == '#' {
            continue
        }
        fields := strings.split(line, "\t", context.temp_allocator)
        assert(len(fields) == 5, "pearuser: a registry line without 5 fields")
        append(&languages, Language{
            name = fields[0],
            repository = fields[1],
            revision = field_given(fields[2]),
            subfolder = field_given(fields[3]),
            extensions = fields[4] == "-" ? "" : fields[4],
        })
    }
    return languages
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

// The first whose extensions name the file's extension, or its whole name, as helix's file-types
// do: Makefile.
language_for_path :: proc(path: string) -> (name: string, ok: bool) {
    base := filepath.base(path)
    extension := strings.trim_prefix(filepath.ext(base), ".")
    for language in languages_read(context.temp_allocator) {
        rest := language.extensions
        for each in strings.split_iterator(&rest, ",") {
            if each == base || (extension != "" && each == extension) {
                return language.name, true
            }
        }
    }
    return
}

@(private = "file")
field_given :: proc(field: string) -> Maybe(string) {
    if field == "-" {
        return nil
    }
    return field
}
