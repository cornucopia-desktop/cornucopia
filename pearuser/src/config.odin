package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import forms "../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"
import "dialog"
import "host"

BUILT_IN :: #load("../build/pearuser.conf", string)

// Which view a file opens in, by extension.
View_Rule :: struct {
    kind:       View_Kind,
    extensions: []string,
}

// A named line. It is a button in its view's row; a bind calls it by name. The tab row shows its
// name and description while the mouse is over it.
Action :: struct {
    view:                           View_Kind,
    name, glyph, line, description: string,
}

// A | between a view's buttons.
Separator :: struct {
    view: View_Kind,
}

Row_Entry :: union #no_nil {
    Action,
    Separator,
}

// Where a bind's chord counts.
Everywhere :: struct {}

// In which tab mode a bind's chord counts.
// A chord that runs a line.
Bind :: struct {
    keys:  string,  // as written
    chord: ui.Chord,
    scope: union #no_nil {
        Everywhere,
        View_Kind,
        dialog.Kind,  // while answering that kind of file dialog
    },
    line:  string,
}

// What opens a text file: the text view, or a program in a terminal tab.
Built_In_Editor :: struct {}

Terminal_Editor :: struct {
    program: string,  // typed into the shell, the file's path after it
}

Editor :: union #no_nil {
    Built_In_Editor,
    Terminal_Editor,
}

// How a folder's listing is laid out, and the folders' under it with no rule of their own.
Shape_Rule :: struct {
    folder: string,  // ~ expanded, cleaned
    shape:  ui.List_Shape,
}

// Rebuilt at each load, in its own arena. The settings pome shares are the host's.
Configuration :: struct {
    arena:     virtual.Arena,
    built_in:  ^forms.File,
    views:     []View_Rule,
    row:       []Row_Entry,  // every view's, in file order
    binds:     []Bind,
    bookmarks: []string,
    shape_rules: []Shape_Rule,  // the user's, then the built-in ones
    locked:    bool,  // a new tab starts locked
    editor:    Editor,
    preview_starts_shown: bool,
    preview_percent: int,  // of the area's width
    sidebar_starts_shown: bool,
}

VIEW_NAMES := [View_Kind]string {
    .Listing  = "listing",
    .Archive  = "archive",
    .Rename   = "rename",
    .Text     = "text",
    .Conf     = "conf",
    .Image    = "image",
    .Terminal = "terminal",
}

SHAPE_NAMES := [ui.List_Shape]string {
    .Lines = "lines",
    .Grid  = "grid",
}

config_read :: proc(app: ^ui.App, file: ^forms.File) {
    pearuser := (^Pearuser)(app)
    configuration := &pearuser.configuration
    first := configuration.built_in == nil
    if first {
        configuration.built_in = forms.read_text("the built-in pearuser.conf", strings.clone_to_cstring(BUILT_IN))
    }
    free_all(virtual.arena_allocator(&configuration.arena))
    context.allocator = virtual.arena_allocator(&configuration.arena)
    configuration.views = views_read(host.file_of(configuration.built_in, file, "view"))
    configuration.row = row_read(host.file_of(configuration.built_in, file, "action", "separator"))
    configuration.binds = binds_read(host.file_of(configuration.built_in, file, "bind"))
    configuration.bookmarks = bookmarks_read(file)
    configuration.shape_rules = shape_rules_read(configuration, file)
    configuration.locked = host.setting_text(configuration.built_in, file, "tabs", "locked") == "true"
    configuration.sidebar_starts_shown = host.setting_text(configuration.built_in, file, "sidebar", "shown") == "true"
    host.settings_read(pearuser, configuration.built_in, file)
    configuration.editor = editor_read(host.setting_text(configuration.built_in, file, "text", "editor"))
    configuration.preview_starts_shown = host.setting_text(configuration.built_in, file, "preview", "shown") == "true"
    percent: i64
    if !forms.integer(host.setting_value(configuration.built_in, file, "preview", "percent"), 10, 90, &percent) {
        fmt.eprintln("pearuser: :percent in (preview) is not a whole number from 10 to 90, so the built-in one")
        forms.integer(host.setting_value(configuration.built_in, configuration.built_in, "preview", "percent"), 10, 90, &percent)
    }
    configuration.preview_percent = int(percent)
    if first {  // later reads leave the toggles be
        pearuser.preview_shown = configuration.preview_starts_shown
        pearuser.sidebar_shown = configuration.sidebar_starts_shown
    }
}

@(private = "file")
editor_read :: proc(word: string) -> Editor {
    switch word {
    case "built-in":
        return Built_In_Editor{}
    case "":
        fmt.eprintln("pearuser: :editor in (text) names no program, so the text view")
        return Built_In_Editor{}
    }
    return Terminal_Editor{word}
}

@(private = "file")
views_read :: proc(source: ^forms.File) -> []View_Rule {
    views := make([dynamic]View_Rule)
    for &form in host.forms_of(source, {"view"}) {
        kind := host.choice_read(string(forms.field_text(source, &form, "kind")), VIEW_NAMES) or_continue
        extensions := make([dynamic]string)
        for &extension in forms.items(forms.field(source, &form, "extensions")) {
            append(&extensions, strings.to_lower(string(extension.text)))
        }
        append(&views, View_Rule{kind, extensions[:]})
    }
    return views[:]
}

@(private = "file")
row_read :: proc(source: ^forms.File) -> []Row_Entry {
    row := make([dynamic]Row_Entry)
    for &form in host.forms_of(source, {"action", "separator"}) {
        view := host.choice_read(string(forms.field_text(source, &form, "view")), VIEW_NAMES) or_continue
        if forms.kind(&form) == "separator" {
            append(&row, Separator{view})
            continue
        }
        text :: proc(source: ^forms.File, form: ^forms.Value, key: cstring) -> string {
            return strings.clone(string(forms.field_text(source, form, key)))
        }
        append(&row, Action{view, text(source, &form, "name"), text(source, &form, "glyph"), text(source, &form, "line"), text(source, &form, "description")})
    }
    return row[:]
}

// (hole host-binds) a bind's scope is pearuser's View_Kind or dialog.Kind; the host reads (bind) forms and leaves the scope word for the app to judge.
@(private = "file")
binds_read :: proc(source: ^forms.File) -> []Bind {
    binds := make([dynamic]Bind)
    for &form in host.forms_of(source, {"bind"}) {
        keys := string(forms.field_text(source, &form, "keys"))
        chord, chord_known := ui.chord_read(keys)
        if !chord_known {
            fmt.eprintfln("pearuser: no such chord %q, at line %d", keys, form.line)
            continue
        }
        bind := Bind{keys = strings.clone(keys), chord = chord, scope = Everywhere{}}
        if forms.field(source, &form, "view") != nil {
            bind.scope = host.choice_read(string(forms.field_text(source, &form, "view")), VIEW_NAMES) or_continue
        } else if forms.field(source, &form, "request") != nil {
            bind.scope = host.choice_read(string(forms.field_text(source, &form, "request")), dialog.KIND_NAMES) or_continue
        }
        bind.line = strings.clone(string(forms.field_text(source, &form, "line")))
        append(&binds, bind)
    }
    return binds[:]
}

// From the user's file only.
@(private = "file")
bookmarks_read :: proc(file: ^forms.File) -> []string {
    bookmarks := make([dynamic]string)
    for &form in host.forms_of(file, {"bookmark"}) {
        append(&bookmarks, strings.clone(string(forms.field_text(file, &form, "path"))))
    }
    return bookmarks[:]
}

@(private = "file")
shape_rules_read :: proc(configuration: ^Configuration, file: ^forms.File) -> []Shape_Rule {
    rules := make([dynamic]Shape_Rule)
    for source in ([]^forms.File{file, configuration.built_in}) {
        for &form in host.forms_of(source, {"listing"}) {
            shape := host.choice_read(string(forms.field_text(source, &form, "shape")), SHAPE_NAMES) or_continue
            folder, _ := filepath.clean(host.home_expand(string(forms.field_text(source, &form, "folder"))))
            append(&rules, Shape_Rule{folder, shape})
        }
    }
    return rules[:]
}

// The shape of the nearest folder with a rule: folder itself, else the closest above it; the
// user's rule before a built-in one for the same folder.
folder_shape :: proc(configuration: ^Configuration, folder: string) -> ui.List_Shape {
    shape, nearest := ui.List_Shape.Lines, -1
    for rule in configuration.shape_rules {
        if len(rule.folder) > nearest && folder_holds(rule.folder, folder) {
            shape, nearest = rule.shape, len(rule.folder)
        }
    }
    return shape
}

// Whether inner is outer or under it.
@(private = "file")
folder_holds :: proc(outer, inner: string) -> bool {
    if !strings.has_prefix(inner, outer) {
        return false
    }
    return len(inner) == len(outer) || strings.has_suffix(outer, "/") || inner[len(outer)] == '/'
}
