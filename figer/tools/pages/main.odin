// pages SOURCE: turns each NAME.page in SOURCE/pages into NAME_page in SOURCE/pages.odin, with #assert
// checks that each :name is a field of the record (pw.page binds Pw, svc_item.page Svc_Item) of
// its kind's type.
package pages

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import forms "../../../vendor/forms/libforms/src"

HEADER :: "// Written by figer/tools/pages from the pages/*.page files. Do not edit.\npackage figer\n\nimport \"base:intrinsics\"\n"

// Each kind: its Control in page.odin, the record field's type, and the keys it takes.
Kind :: struct {
    name:       string,
    bound:      string,  // its Bound_Kind; "" for level, button and gap, which have their own
    field_type: string,  // "" for a kind with no field
    keys:       []string,
}

KINDS := [?]Kind{
    {"show", "Show", "string", {"name", "label"}},
    {"cycle", "Cycle", "Cycle", {"name", "label"}},
    {"toggle", "Toggle", "bool", {"name", "label"}},
    {"text", "Text", "Text", {"name", "label"}},
    {"secret", "Secret", "Text", {"name", "label"}},
    {"list", "List", "Rows", {"name", "label"}},
    {"outline", "Outline", "Outline", {"name", "label"}},
    {"arrange", "Arrange", "Arrangement", {"name", "label"}},
    {"level", "", "int", {"name", "label", "step", "limit", "unit"}},
    {"button", "", "", {"name", "label"}},
    {"gap", "", "", {}},
}

main :: proc() {
    if len(os.args) != 2 {
        fmt.eprintln("usage: pages SOURCE")
        os.exit(1)
    }
    if !pages_write(os.args[1]) {
        os.exit(1)
    }
}

pages_write :: proc(source: string) -> bool {
    paths, _ := filepath.glob(fmt.tprintf("%s/pages/*.page", source), context.temp_allocator)
    slice.sort(paths)
    output := strings.builder_make()
    strings.write_string(&output, HEADER)
    for path in paths {
        if !page_write(&output, path) {
            return false
        }
    }
    path := fmt.tprintf("%s/pages.odin", source)
    if os.write_entire_file_from_string(path, strings.to_string(output)) != nil {
        fmt.eprintfln("pages: cannot write %s", path)
        return false
    }
    return true
}

// One page: NAME_page, then the asserts on its record.
page_write :: proc(output: ^strings.Builder, path: string) -> bool {
    file := forms.read(strings.clone_to_cstring(path, context.temp_allocator))
    defer forms.close(file)
    if problem := forms.problem(file); problem != nil {
        fmt.eprintln(problem)
        return false
    }
    base := filepath.base(path)
    name := strings.trim_suffix(base, ".page")
    record := strings.to_ada_case(name, context.temp_allocator)
    all := forms.items(forms.all(file))
    if len(all) != 1 || forms.kind(&all[0]) != "page" {
        fmt.eprintfln("%s: a page file holds one (page ...) form", base)
        return false
    }
    asserts := strings.builder_make(context.temp_allocator)
    fmt.sbprintf(output, "\n%s_page := Page(%s){{controls = {{\n", name, record)
    for &control in forms.items(&all[0])[1:] {
        if !control_write(output, &asserts, base, record, &control) {
            return false
        }
    }
    fmt.sbprintf(output, "}}}}\n%s", strings.to_string(asserts))
    return true
}

control_write :: proc(output, asserts: ^strings.Builder, base, record: string, control: ^forms.Value) -> bool {
    location := fmt.tprintf("%s:%d", base, control.line)
    kind, known := kind_find(string(forms.kind(control)))
    if !known {
        fmt.eprintfln("%s: no kind %s; the kinds are show, cycle, level, toggle, text, secret, list, outline, arrange, button and gap", location, forms.kind(control))
        return false
    }
    values: map[string]string
    values.allocator = context.temp_allocator
    items := forms.items(control)[1:]
    for index := 0; index < len(items); index += 2 {
        key := string(items[index].text)
        if items[index].type != forms.SYMBOL || !strings.has_prefix(key, ":") || index + 1 >= len(items) {
            fmt.eprintfln("%s: %s takes :key value pairs", location, kind.name)
            return false
        }
        key = key[1:]
        if !slice.contains(kind.keys, key) {
            fmt.eprintfln("%s: %s takes no :%s", location, kind.name, key)
            return false
        }
        if items[index + 1].type == forms.LIST {
            fmt.eprintfln("%s: :%s is a symbol or text; a page is compiled in, so it takes no from", location, key)
            return false
        }
        values[key] = string(items[index + 1].text)
    }
    if kind.name == "gap" {
        strings.write_string(output, "    Gap{},\n")
        return true
    }
    field, named := values["name"]
    if !named {
        fmt.eprintfln("%s: %s needs a :name", location, kind.name)
        return false
    }
    label := fmt.tprintf("%q", values["label"] or_else "")
    switch kind.name {
    case "button":
        fmt.sbprintf(output, "    Button{{%q, %s}},\n", field, label)
        return true
    case "level":
        step, step_ok := strconv.parse_int(values["step"] or_else "1")
        limit, limit_ok := strconv.parse_int(values["limit"] or_else "")
        if !step_ok || !limit_ok || step <= 0 || limit <= 0 {
            fmt.eprintfln("%s: level needs a :limit, and its :step and :limit are whole numbers above 0", location)
            return false
        }
        unit := fmt.tprintf("%q", values["unit"] or_else "")
        fmt.sbprintf(output, "    Level{{%q, %s, offset_of_by_string(%s, %q), %d, %d, %s}},\n", field, label, record, field, step, limit, unit)
    case:
        fmt.sbprintf(output, "    Bound{{.%s, %q, %s, offset_of_by_string(%s, %q)}},\n", kind.bound, field, label, record, field)
    }
    fmt.sbprintf(asserts, "#assert(intrinsics.type_has_field(%s, %q), \"%s: %s has no field %s\")\n", record, field, location, record, field)
    fmt.sbprintf(asserts, "#assert(intrinsics.type_field_type(%s, %q) == %s, \"%s: %s.%s is not a %s, as %s needs\")\n",
        record, field, kind.field_type, location, record, field, kind.field_type, kind.name)
    return true
}

kind_find :: proc(name: string) -> (Kind, bool) {
    for kind in KINDS {
        if kind.name == name {
            return kind, true
        }
    }
    return {}, false
}
