// A folder as text: an entry a line, a folder's ending in /. A save applies the edits: a line
// changed renames its entry, a line gone sends it to the trash, a new line makes a file, or a
// folder when it ends in /. Moving into another folder is mv's. An unedited listing follows its
// folder.
package pome

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"
import "pear:helix"
import "pear:listing"
import "pear:operations"
import "pear:text"

Listing_Plan :: struct {
    renames: [dynamic][2]string,  // a name, and the name it takes
    trashes: [dynamic]string,
    makes:   [dynamic]string,  // a folder when it ends in /
}

// folder into the document at index. The problem, else "".
listing_open :: proc(pome: ^Pome, index: int, folder: string) -> string {
    names, problem := listing_read(folder)
    if problem != nil {
        return fmt.tprintf("cannot list %s: %s", folder, os.error_string(problem))
    }
    document := &pome.documents[index]
    text.open_contents(document, folder, listing_text(names))
    pome.texts_opened += 1
    document.id = pome.texts_opened
    listed_set(pome, index, names)
    ui.watch_add(&pome.watch, folder)
    return ""
}

// Each unedited listing read again, once its folder changed.
listings_follow :: proc(pome: ^Pome) {
    if !ui.watch_take(&pome.watch) {
        return
    }
    for &document, index in pome.documents[:pome.document_count] {
        if _, is_listing := pome.listed[index].?; is_listing && !text.modified(&document) {
            listing_refresh(pome, index)
        }
    }
}

// The entry on the caret's line, else false.
listing_at_caret :: proc(pome: ^Pome) -> (path: string, ok: bool) {
    if _, is_listing := pome.listed[pome.shown].?; !is_listing {
        return
    }
    shown := document_shown(pome)
    name := strings.trim_right(strings.trim_space(helix.line(shown.document, text.caret(shown).line)), "/")
    if name == "" {
        return
    }
    return filepath.join({ui.path_string(&shown.path), name}, context.temp_allocator) or_else "", true
}

// The listing's edits applied, then the folder read again. What to say, or the problem.
listing_save :: proc(pome: ^Pome, index: int) -> (said: string, ok: bool) {
    document := &pome.documents[index]
    folder := ui.path_string(&document.path)
    typed := make([dynamic]string, context.temp_allocator)
    for line in strings.split_lines(text.contents(document), context.temp_allocator) {
        if name := strings.trim_space(line); name != "" {
            append(&typed, name)
        }
    }
    plan, problem := listing_plan(pome.listed[index].?[:], typed[:])
    if problem != "" {
        return fmt.tprintf("not saved: %s", problem), false
    }
    path_of := proc(folder, name: string) -> string {
        return filepath.join({folder, strings.trim_right(name, "/")}, context.temp_allocator) or_else ""
    }
    defer listing_refresh(pome, index)
    trashed := make([dynamic]string, context.temp_allocator)
    for name in plan.trashes {
        append(&trashed, path_of(folder, name))
    }
    if _, trash_problem, trashed_all := operations.trash(trashed[:]); !trashed_all {
        return trash_problem, false
    }
    from := make([dynamic]string, context.temp_allocator)
    to := make([dynamic]string, context.temp_allocator)
    for rename in plan.renames {
        append(&from, path_of(folder, rename[0]))
        append(&to, strings.trim_right(rename[1], "/"))
    }
    if _, rename_problem, renamed := operations.rename(from[:], to[:]); !renamed {
        return rename_problem, false
    }
    for name in plan.makes {
        if make_problem := entry_make(path_of(folder, name), strings.has_suffix(name, "/")); make_problem != nil {
            return fmt.tprintf("cannot make %s: %s", name, os.error_string(make_problem)), false
        }
    }
    return fmt.tprintf("%d renamed, %d trashed, %d made", len(plan.renames), len(plan.trashes), len(plan.makes)), true
}

// What turns old's names into typed's. A name kept anchors both; between two anchors, the names
// gone and the names new pair in order as renames, the rest gone trashed and the rest new made.
// Temp-allocated.
listing_plan :: proc(old, typed: []string) -> (plan: Listing_Plan, problem: string) {
    context.allocator = context.temp_allocator
    in_old, in_typed := make(map[string]bool), make(map[string]bool)
    for name in old {
        in_old[name] = true
    }
    for name in typed {
        if in_typed[name] {
            return plan, fmt.tprintf("%s is there twice", name)
        }
        if slash := strings.index_byte(name, '/'); slash >= 0 && slash < len(name) - 1 {
            return plan, fmt.tprintf("%s: a name has a / only at its end; mv moves", name)
        }
        in_typed[name] = true
    }
    gone := make(map[string][dynamic]string)  // after each anchor, "" the start
    anchor := ""
    for name in old {
        if in_typed[name] {
            anchor = name
        } else {
            names := gone[anchor]
            append(&names, name)
            gone[anchor] = names
        }
    }
    paired := make(map[string]bool)
    anchor = ""
    for name in typed {
        if in_old[name] {
            anchor = name
            continue
        }
        names := gone[anchor]
        if len(names) == 0 {
            append(&plan.makes, name)
            continue
        }
        append(&plan.renames, [2]string{names[0], name})
        paired[names[0]] = true
        ordered_remove(&names, 0)
        gone[anchor] = names
    }
    for name in old {
        if !in_typed[name] && !paired[name] {
            append(&plan.trashes, name)
        }
    }
    return plan, ""
}

@(private = "file")
listing_refresh :: proc(pome: ^Pome, index: int) {
    document := &pome.documents[index]
    names, problem := listing_read(ui.path_string(&document.path))
    if problem != nil {
        return
    }
    text.contents_replace(document, listing_text(names))
    listed_set(pome, index, names)
}

// The names, a folder's ending in /. Temp-allocated.
@(private = "file")
listing_read :: proc(folder: string) -> (names: []string, problem: os.Error) {
    entries := listing.read(folder) or_return
    names = make([]string, len(entries), context.temp_allocator)
    for entry, index in entries {
        names[index] = entry.is_directory ? strings.concatenate({entry.name, "/"}, context.temp_allocator) : entry.name
    }
    return names, nil
}

@(private = "file")
listing_text :: proc(names: []string) -> string {
    if len(names) == 0 {
        return ""
    }
    return strings.concatenate({strings.join(names, "\n", context.temp_allocator), "\n"}, context.temp_allocator)
}

@(private = "file")
listed_set :: proc(pome: ^Pome, index: int, names: []string) {
    if _, is_listing := pome.listed[index].?; !is_listing {
        pome.listed[index] = make([dynamic]string)
    }
    held, _ := &pome.listed[index].?
    for name in held {
        delete(name)
    }
    clear(held)
    for name in names {
        append(held, strings.clone(name))
    }
}

// A new empty file, or folder; never over what is there.
@(private = "file")
entry_make :: proc(path: string, is_folder: bool) -> os.Error {
    if is_folder {
        return os.make_directory(path)
    }
    file := os.open(path, {.Write, .Create, .Excl}, os.perm(0o644)) or_return
    return os.close(file)
}
