package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import forms "../../libforms/src"
import ui "../../libsc2ui/src"

BUILT_IN :: #load("pearuser.conf", string)

// Which view a file opens in, by extension.
View_Rule :: struct {
    kind:       View_Kind,
    extensions: []string,
}

// A named line. It is a button in its view's row; a bind calls it by name.
Action :: struct {
    view:              View_Kind,
    name, glyph, line: string,
}

// A | between a view's buttons.
Separator :: struct {
    view: View_Kind,
}

Row_Entry :: union #no_nil {
    Action,
    Separator,
}

Bind_Action :: distinct string  // an action's name
Bind_Line :: distinct string

Bind :: struct {
    keys: string,
    call: union #no_nil {
        Bind_Action,
        Bind_Line,
    },
}

Language :: enum {
    Pearline,
    Bash,
}

// Rebuilt at each load, in its own arena.
Configuration :: struct {
    arena:     virtual.Arena,
    built_in:  ^forms.File,
    views:     []View_Rule,
    row:       []Row_Entry,  // every view's, in file order
    binds:     []Bind,
    bookmarks: []string,
    locked:    bool,  // a new tab starts locked
    language:  Language,
}

VIEW_NAMES := [View_Kind]string {
    .Listing  = "listing",
    .Archive  = "archive",
    .Text     = "text",
    .Conf     = "conf",
    .Image    = "image",
    .Terminal = "terminal",
}

LANGUAGE_NAMES := [Language]string {
    .Pearline = "pearline",
    .Bash     = "bash",
}

config_read :: proc(app: ^ui.App, file: ^forms.File) {
    configuration := &(^Pearuser)(app).configuration
    if configuration.built_in == nil {
        configuration.built_in = forms.read_text("the built-in pearuser.conf", strings.clone_to_cstring(BUILT_IN))
    }
    free_all(virtual.arena_allocator(&configuration.arena))
    context.allocator = virtual.arena_allocator(&configuration.arena)
    views := make([dynamic]View_Rule)
    for &form in forms_of(configuration, file, {"view"}) {
        source := file_of(configuration, file, "view")
        kind, known := choice_read(string(forms.field_text(source, &form, "kind")), VIEW_NAMES)
        if !known {
            continue
        }
        extensions := make([dynamic]string)
        for &extension in forms.items(forms.field(source, &form, "extensions")) {
            append(&extensions, strings.to_lower(string(extension.text)))
        }
        append(&views, View_Rule{kind, extensions[:]})
    }
    configuration.views = views[:]
    row := make([dynamic]Row_Entry)
    for &form in forms_of(configuration, file, {"action", "separator"}) {
        source := file_of(configuration, file, "action", "separator")
        view, known := choice_read(string(forms.field_text(source, &form, "view")), VIEW_NAMES)
        if !known {
            continue
        }
        if forms.kind(&form) == "separator" {
            append(&row, Separator{view})
        } else {
            text :: proc(source: ^forms.File, form: ^forms.Value, key: cstring) -> string {
                return strings.clone(string(forms.field_text(source, form, key)))
            }
            append(&row, Action{view, text(source, &form, "name"), text(source, &form, "glyph"), text(source, &form, "line")})
        }
    }
    configuration.row = row[:]
    binds := make([dynamic]Bind)
    for &form in forms_of(configuration, file, {"bind"}) {
        source := file_of(configuration, file, "bind")
        bind := Bind{keys = strings.clone(string(forms.field_text(source, &form, "keys")))}
        call := forms.items(&form)[len(forms.items(&form)) - 1]
        call_items := forms.items(&call)
        if len(call_items) != 2 {
            fmt.eprintfln("pearuser: a bind ends in (:action NAME) or (:line \"LINE\"), at line %d", form.line)
            continue
        }
        switch string(call_items[0].text) {
        case ":action":
            bind.call = Bind_Action(strings.clone(string(call_items[1].text)))
        case ":line":
            bind.call = Bind_Line(strings.clone(string(call_items[1].text)))
        case:
            fmt.eprintfln("pearuser: a bind ends in (:action NAME) or (:line \"LINE\"), at line %d", form.line)
            continue
        }
        append(&binds, bind)
    }
    configuration.binds = binds[:]
    bookmarks := make([dynamic]string)
    for &form in forms.items(forms.all(file)) {
        if forms.kind(&form) == "bookmark" {
            append(&bookmarks, strings.clone(string(forms.field_text(file, &form, "path"))))
        }
    }
    configuration.bookmarks = bookmarks[:]
    configuration.locked = setting_text(configuration, file, "tabs", "locked") == "true"
    configuration.language, _ = choice_read(setting_text(configuration, file, "command-line", "language"), LANGUAGE_NAMES)
}

// The forms of these kinds in the user's file, or in the built-in one when the user's has none.
@(private = "file")
forms_of :: proc(configuration: ^Configuration, file: ^forms.File, kinds: []cstring) -> []forms.Value {
    source := file_of(configuration, file, ..kinds)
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

@(private = "file")
file_of :: proc(configuration: ^Configuration, file: ^forms.File, kinds: ..cstring) -> ^forms.File {
    for &form in forms.items(forms.all(file)) {
        for kind in kinds {
            if forms.kind(&form) == kind {
                return file
            }
        }
    }
    return configuration.built_in
}

// :key's text in the first form of kind that has it: the user's file first, then the built-in one.
@(private = "file")
setting_text :: proc(configuration: ^Configuration, file: ^forms.File, kind, key: cstring) -> string {
    for source in ([]^forms.File{file, configuration.built_in}) {
        for &form in forms.items(forms.all(source)) {
            if forms.kind(&form) == kind && forms.field(source, &form, key) != nil {
                return strings.clone(string(forms.field_text(source, &form, key)))
            }
        }
    }
    return ""
}

@(private = "file")
choice_read :: proc(word: string, names: [$T]string) -> (choice: T, known: bool) {
    for name, candidate in names {
        if name == word {
            return candidate, true
        }
    }
    fmt.eprintfln("pearuser: no such choice %q", word)
    return
}
