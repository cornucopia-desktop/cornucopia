// The settings both apps read the same way, and the reading of a conf file over its built-in one.
package host

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import forms "../../../vendor/forms/libforms/src"
import "../helix"

Settings :: struct {
    language:       Language,
    pick_warning:   int,  // MB fff's index of a folder may take before a popup asks
    find_start:     Find_Start,
    folders_first:  bool,  // completions list folders before files
    ops_first:      bool,  // a step's first word lists ops before programs
    indent:         helix.Indent,  // for a text with no indent of its own yet
    caret_centered: bool,  // a new text keeps its caret's line centered
    completion:     bool,  // typing in a new text opens its servers' completion list
    hover:          bool,  // a new text shows what its servers say of the name the mouse rests on
    workspace:      Workspace_Finding,
    binds:          []Bind,
}

// What the command line runs.
Language :: enum {
    Pearline,
    Bash,
}

// Where a find's first down goes: the first match past the caret, or the first in the file.
Find_Start :: enum {
    Cursor,
    File,
}

LANGUAGE_NAMES := [Language]string {
    .Pearline = "pearline",
    .Bash     = "bash",
}

FIND_START_NAMES := [Find_Start]string {
    .Cursor = "cursor",
    .File   = "file",
}

INDENT_NAMES := [helix.Indent]string {
    .Language = "language",
    .Tabs     = "tabs",
    .Spaces   = "spaces",
}

// From file over built_in; scopes are the (bind) fields the app judges. In the caller's allocator,
// which the app frees at the next read.
settings_read :: proc(host: ^Host, built_in, file: ^forms.File, scopes: []Scope_Words) {
    settings := &host.settings
    settings.binds = binds_read(file_of(built_in, file, "bind"), scopes)
    settings.language, _ = choice_read(setting_text(built_in, file, "command-line", "language"), LANGUAGE_NAMES)
    warning: i64
    if !forms.integer(setting_value(built_in, file, "pick", "warning"), 1, i64(max(int)), &warning) {
        fmt.eprintfln("%s: :warning in (pick) is not a whole number of MB above 0, so the built-in one", host.name)
        forms.integer(setting_value(built_in, built_in, "pick", "warning"), 1, i64(max(int)), &warning)
    }
    settings.pick_warning = int(warning)
    settings.find_start, _ = choice_read(setting_text(built_in, file, "find", "start"), FIND_START_NAMES)
    settings.folders_first = setting_text(built_in, file, "complete", "folders-first") == "true"
    settings.ops_first = setting_text(built_in, file, "complete", "ops-first") == "true"
    settings.indent, _ = choice_read(setting_text(built_in, file, "text", "indent"), INDENT_NAMES)
    settings.caret_centered = setting_text(built_in, file, "text", "caret-centered") == "true"
    settings.completion = setting_text(built_in, file, "text", "completion") == "true"
    settings.hover = setting_text(built_in, file, "text", "hover") == "true"
    settings.workspace = {
        markers = strings.fields(setting_text(built_in, file, "workspace", "markers")),
        parents = strings.fields(setting_text(built_in, file, "workspace", "parents")),
        skip    = strings.fields(setting_text(built_in, file, "workspace", "skip")),
    }
}

// The forms of these kinds in source. Temp-allocated.
forms_of :: proc(source: ^forms.File, kinds: []cstring) -> []forms.Value {
    found := make([dynamic]forms.Value, context.temp_allocator)
    for form in forms.items(forms.all(source)) {
        form := form
        for kind in kinds {
            if forms.kind(&form) == kind {
                append(&found, form)
            }
        }
    }
    return found[:]
}

// The user's file when it has a form of these kinds, else the built-in one.
file_of :: proc(built_in, file: ^forms.File, kinds: ..cstring) -> ^forms.File {
    if len(forms_of(file, kinds)) > 0 {
        return file
    }
    return built_in
}

// :key's value in the first form of kind that has it: the user's file first, then the built-in one.
setting_value :: proc(built_in, file: ^forms.File, kind, key: cstring) -> ^forms.Value {
    for source in ([]^forms.File{file, built_in}) {
        for &form in forms.items(forms.all(source)) {
            if forms.kind(&form) != kind {
                continue
            }
            if value := forms.field(source, &form, key); value != nil {
                return value
            }
        }
    }
    return nil
}

setting_text :: proc(built_in, file: ^forms.File, kind, key: cstring) -> string {
    value := setting_value(built_in, file, kind, key)
    if value == nil {
        return ""
    }
    return strings.clone(value.type != forms.LIST ? string(value.text) : "")
}

choice_read :: proc(word: string, names: [$T]string) -> (choice: T, known: bool) {
    for name, candidate in names {
        if name == word {
            return candidate, true
        }
    }
    fmt.eprintfln("%s: no such choice %q", filepath.base(os.args[0]), word)
    return
}
