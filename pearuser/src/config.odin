package pearuser

import "core:fmt"
import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import forms "../../vendor/forms/libforms/src"
import ui "libs:libsc2ui/src"
import "helix"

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
Every_Mode :: struct {}

// A chord that runs a line.
Bind :: struct {
    keys:  string,  // as written
    chord: ui.Chord,
    scope: union #no_nil {
        Everywhere,
        View_Kind,
    },
    mode:  union #no_nil {
        Every_Mode,
        Tab_Mode,
    },
    line:  string,
}

Language :: enum {
    Pearline,
    Bash,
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

// Rebuilt at each load, in its own arena.
Configuration :: struct {
    arena:     virtual.Arena,
    built_in:  ^forms.File,
    views:     []View_Rule,
    row:       []Row_Entry,  // every view's, in file order
    binds:     []Bind,
    bookmarks: []string,
    shape_rules: []Shape_Rule,  // the user's, then the built-in ones
    locked:    bool,  // a new tab starts locked
    language:  Language,
    pick_warning: int,  // MB fff's index of a folder may take before a popup asks
    find_start: Find_Start,
    folders_first: bool,  // completions list folders before files
    ops_first: bool,  // a step's first word lists ops before programs
    indent:    helix.Indent,  // for a text with no indent of its own yet
    editor:    Editor,
    caret_centered: bool,  // a new text tab keeps its caret's line centered
    completion: bool,  // typing in a new text tab opens its servers' completion list
    hover: bool,  // a new text tab shows what its servers say of the name the mouse rests on
    preview_starts_shown: bool,
    preview_percent: int,  // of the area's width
    sidebar_starts_shown: bool,
    tab_mode_at_start: Tab_Mode,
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

INDENT_NAMES := [helix.Indent_Kind]string {
    .Language = "language",
    .Tabs     = "tabs",
    .Spaces   = "spaces",
}

SHAPE_NAMES := [ui.List_Shape]string {
    .Lines = "lines",
    .Grid  = "grid",
}

TAB_MODE_NAMES := [Tab_Mode]string {
    .Many   = "many",
    .Single = "single",
}

// Where a find's first down goes: the first match past the caret, or the first in the file.
Find_Start :: enum {
    Cursor,
    File,
}

FIND_START_NAMES := [Find_Start]string {
    .Cursor = "cursor",
    .File   = "file",
}

LANGUAGE_NAMES := [Language]string {
    .Pearline = "pearline",
    .Bash     = "bash",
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
    configuration.views = views_read(file_of(configuration, file, "view"))
    configuration.row = row_read(file_of(configuration, file, "action", "separator"))
    configuration.binds = binds_read(file_of(configuration, file, "bind"))
    configuration.bookmarks = bookmarks_read(file)
    configuration.shape_rules = shape_rules_read(configuration, file)
    configuration.locked = setting_text(configuration, file, "tabs", "locked") == "true"
    configuration.tab_mode_at_start, _ = choice_read(setting_text(configuration, file, "tabs", "mode"), TAB_MODE_NAMES)
    configuration.sidebar_starts_shown = setting_text(configuration, file, "sidebar", "shown") == "true"
    configuration.language, _ = choice_read(setting_text(configuration, file, "command-line", "language"), LANGUAGE_NAMES)
    warning: i64
    if !forms.integer(setting_value(configuration, file, "pick", "warning"), 1, i64(max(int)), &warning) {
        fmt.eprintln("pearuser: :warning in (pick) is not a whole number of MB above 0, so the built-in one")
        forms.integer(setting_value(configuration, configuration.built_in, "pick", "warning"), 1, i64(max(int)), &warning)
    }
    configuration.pick_warning = int(warning)
    configuration.find_start, _ = choice_read(setting_text(configuration, file, "find", "start"), FIND_START_NAMES)
    configuration.folders_first = setting_text(configuration, file, "complete", "folders-first") == "true"
    configuration.ops_first = setting_text(configuration, file, "complete", "ops-first") == "true"
    configuration.indent.kind, _ = choice_read(setting_text(configuration, file, "text", "indent"), INDENT_NAMES)
    width: i64
    if !forms.integer(setting_value(configuration, file, "text", "indent-width"), 1, 8, &width) {
        fmt.eprintln("pearuser: :indent-width in (text) is not a whole number from 1 to 8, so the built-in one")
        forms.integer(setting_value(configuration, configuration.built_in, "text", "indent-width"), 1, 8, &width)
    }
    configuration.indent.width = uint(width)
    configuration.editor = editor_read(setting_text(configuration, file, "text", "editor"))
    configuration.caret_centered = setting_text(configuration, file, "text", "caret-centered") == "true"
    configuration.completion = setting_text(configuration, file, "text", "completion") == "true"
    configuration.hover = setting_text(configuration, file, "text", "hover") == "true"
    configuration.preview_starts_shown = setting_text(configuration, file, "preview", "shown") == "true"
    percent: i64
    if !forms.integer(setting_value(configuration, file, "preview", "percent"), 10, 90, &percent) {
        fmt.eprintln("pearuser: :percent in (preview) is not a whole number from 10 to 90, so the built-in one")
        forms.integer(setting_value(configuration, configuration.built_in, "preview", "percent"), 10, 90, &percent)
    }
    configuration.preview_percent = int(percent)
    if first {  // later reads leave the toggles be
        pearuser.preview_shown = configuration.preview_starts_shown
        pearuser.sidebar_shown = configuration.sidebar_starts_shown
        pearuser.tab_mode = configuration.tab_mode_at_start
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
    for &form in forms_of(source, {"view"}) {
        kind := choice_read(string(forms.field_text(source, &form, "kind")), VIEW_NAMES) or_continue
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
    for &form in forms_of(source, {"action", "separator"}) {
        view := choice_read(string(forms.field_text(source, &form, "view")), VIEW_NAMES) or_continue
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

@(private = "file")
binds_read :: proc(source: ^forms.File) -> []Bind {
    binds := make([dynamic]Bind)
    for &form in forms_of(source, {"bind"}) {
        keys := string(forms.field_text(source, &form, "keys"))
        chord, chord_known := ui.chord_read(keys)
        if !chord_known {
            fmt.eprintfln("pearuser: no such chord %q, at line %d", keys, form.line)
            continue
        }
        bind := Bind{keys = strings.clone(keys), chord = chord, scope = Everywhere{}, mode = Every_Mode{}}
        if forms.field(source, &form, "view") != nil {
            bind.scope = choice_read(string(forms.field_text(source, &form, "view")), VIEW_NAMES) or_continue
        }
        if forms.field(source, &form, "mode") != nil {
            bind.mode = choice_read(string(forms.field_text(source, &form, "mode")), TAB_MODE_NAMES) or_continue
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
    for &form in forms_of(file, {"bookmark"}) {
        append(&bookmarks, strings.clone(string(forms.field_text(file, &form, "path"))))
    }
    return bookmarks[:]
}

@(private = "file")
shape_rules_read :: proc(configuration: ^Configuration, file: ^forms.File) -> []Shape_Rule {
    rules := make([dynamic]Shape_Rule)
    for source in ([]^forms.File{file, configuration.built_in}) {
        for &form in forms_of(source, {"listing"}) {
            shape := choice_read(string(forms.field_text(source, &form, "shape")), SHAPE_NAMES) or_continue
            folder, _ := filepath.clean(home_expand(string(forms.field_text(source, &form, "folder"))))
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

// The forms of these kinds in source.
@(private = "file")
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
@(private = "file")
file_of :: proc(configuration: ^Configuration, file: ^forms.File, kinds: ..cstring) -> ^forms.File {
    if len(forms_of(file, kinds)) > 0 {
        return file
    }
    return configuration.built_in
}

// :key's value in the first form of kind that has it: the user's file first, then the built-in one.
@(private = "file")
setting_value :: proc(configuration: ^Configuration, file: ^forms.File, kind, key: cstring) -> ^forms.Value {
    for source in ([]^forms.File{file, configuration.built_in}) {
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

@(private = "file")
setting_text :: proc(configuration: ^Configuration, file: ^forms.File, kind, key: cstring) -> string {
    value := setting_value(configuration, file, kind, key)
    if value == nil {
        return ""
    }
    return strings.clone(value.type != forms.LIST ? string(value.text) : "")
}

@(private)
choice_read :: proc(word: string, names: [$T]string) -> (choice: T, known: bool) {
    for name, candidate in names {
        if name == word {
            return candidate, true
        }
    }
    fmt.eprintfln("pearuser: no such choice %q", word)
    return
}
