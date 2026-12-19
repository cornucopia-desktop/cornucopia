// :pkg, packages through xbps. With no query the list has the updates, then the packages asked
// for by name (xbps's manual ones); a query finds the installed ones by name or description, and
// from PKG_SEARCH_LENGTH letters the repositories' others too. Enter on a package opens it in
// place: Installed, Manual and Hold install, remove and mark it as root, and Files lists its files
// in the terminal. Update all runs in the terminal, where it can be watched. Any change to the
// package database, from figer or not, reads again.
package figer

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import terminal "libs:libterminal/src"
import ui "libs:libsc2ui/src"

PKG_SEARCH_LENGTH :: 3  // a shorter query finds installed packages only
PKG_DATABASE :: "/var/db/xbps"

Pkg :: struct {
    updates:  string,
    orphans:  string,
    packages: Outline,
}

// An open package's form.
Pkg_Item :: struct {
    installed: bool,
    manual:    bool,
    held:      bool,
}

Pkg_Package :: struct {
    name, version, description: string,
    installed, manual, held:    bool,
}

// A listed package, and its form.
Pkg_Row :: struct {
    listed: Pkg_Package,
    form:   Pkg_Item,
}

// What a job of a read is for.
Pkg_Part :: enum {
    Installed,
    Manual,
    Held,
    Orphans,
    Updates,
    Search,
}

// What the reads running take.
Pkg_Report :: struct {
    installed:   [dynamic]Pkg_Package,
    manual:      map[string]struct{},
    held:        map[string]struct{},
    orphans:     [dynamic]string,
    updates:     map[string]string,  // the version each brings, by name
    updates_ran: bool,
    found:       [dynamic]Pkg_Package,
}

pkg: Pkg = {updates = "reading", orphans = "reading"}
pkg_read := Read(Pkg_Part){begin = pkg_read_begin, take = pkg_take, show = pkg_show, watched = true}
pkg_updates_read := Read(Pkg_Part){begin = pkg_updates_read_begin, take = pkg_take, show = pkg_updates_show, watched = true}
pkg_search_read := Read(Pkg_Part){begin = pkg_search_read_begin, take = pkg_take, show = pkg_search_show}
pkg_report: Pkg_Report
pkg_installed: []Pkg_Package    // of the read shown, sorted by name
pkg_updates: map[string]string  // of the updates read shown
pkg_found: []Pkg_Package        // of the search shown, for a query that may be older
pkg_rows: [dynamic]Pkg_Row        // in the order of the outline's items
pkg_labels: virtual.Arena         // the items' labels, until the next filter
pkg_query: Text
pkg_watch: ui.Watch

@(init)
pkg_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"pkg", paged(pkg_page, &pkg, pkg_start, pkg_fill, pkg_act, watched = true), false})
}

pkg_start :: proc(figer: ^Figer) {
    pkg.packages.form = pkg_item_page.controls
    watch_folder_start(&pkg_watch, PKG_DATABASE)
    read_start(&pkg_read)
    read_start(&pkg_updates_read)
}

pkg_fill :: proc(figer: ^Figer, query: string) {
    if ui.watch_take(&pkg_watch) {
        read_follow(&pkg_read)
        read_follow(&pkg_updates_read)
    }
    read_end(figer, &pkg_read)
    read_end(figer, &pkg_updates_read)
    read_end(figer, &pkg_search_read)
    if query != text_string(&pkg_query) {
        pkg_query.length = copy(pkg_query.buffer[:], query)
        pkg.packages.cursor = 0
        // (hole pkg-search-debounce :tags (perf figer) :sev polish) :pkg spawns xbps-query -Rs on every keystroke past 3 chars and re-runs xbps-install -Mun on every visit; needs a typing debounce or Enter trigger and an update TTL.
        if len(query) >= PKG_SEARCH_LENGTH {
            read_start(&pkg_search_read)
        }
        pkg_filter()
    }
}

pkg_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Press:
        switch event.name {
        case "update":
            run(figer, "sudo xbps-install -Su")
        case "remove_orphans":
            read_change_start_as_root(&pkg_read, "xbps-remove", "-oy")
        }
    case Pick:
        outline_flip(&pkg.packages, event.row)
    case Item_Change:
        chosen, item := pkg_rows[event.row].listed, pkg_rows[event.row].form
        switch event.name {
        case "installed":
            if item.installed {
                read_change_start_as_root(&pkg_read, "xbps-install", "-y", "--", chosen.name)
            } else {
                read_change_start_as_root(&pkg_read, "xbps-remove", "-Ry", "--", chosen.name)
            }
        case "manual":
            pkg_mark(figer, &pkg_rows[event.row], item.manual ? "manual" : "auto")
        case "held":
            pkg_mark(figer, &pkg_rows[event.row], item.held ? "hold" : "unhold")
        }
    case Item_Press:
        chosen := pkg_rows[event.row].listed
        if quoted, ok := terminal.quote(chosen.name); ok {
            run(figer, strings.concatenate({chosen.installed ? "xbps-query -f " : "xbps-query -Rf ", quoted}, context.temp_allocator))
        } else {
            say(figer, "this name holds a control character, so it cannot be typed in the terminal")
        }
    }
}

// xbps-pkgdb's mark; only an installed package has one.
pkg_mark :: proc(figer: ^Figer, row: ^Pkg_Row, mode: string) {
    if !row.listed.installed {
        say(figer, strings.concatenate({row.listed.name, " is not installed"}, context.temp_allocator))
        row.form.manual, row.form.held = row.listed.manual, row.listed.held
        return
    }
    read_change_start_as_root(&pkg_read, "xbps-pkgdb", "-m", mode, "--", row.listed.name)
}

// (hole pkg-pacman :tags (figer post-release-feature) :sev gap) pkg drives xbps only; on a system with pacman and no xbps every read fails.
pkg_read_begin :: proc() {
    allocator := read_allocator(&pkg_read)
    pkg_report.installed = make([dynamic]Pkg_Package, allocator)
    pkg_report.manual = make(map[string]struct{}, allocator)
    pkg_report.held = make(map[string]struct{}, allocator)
    pkg_report.orphans = make([dynamic]string, allocator)
    read_job_start(&pkg_read, .Installed, "xbps-query", "-l")
    read_job_start(&pkg_read, .Manual, "xbps-query", "-m")
    read_job_start(&pkg_read, .Held, "xbps-query", "-H")
    read_job_start(&pkg_read, .Orphans, "xbps-query", "-O")
}

// The repositories' index in memory, fresh each time, so it needs no root.
pkg_updates_read_begin :: proc() {
    pkg_report.updates = make(map[string]string, read_allocator(&pkg_updates_read))
    pkg_report.updates_ran = false
    read_job_start(&pkg_updates_read, .Updates, "xbps-install", "-Mun")
}

pkg_search_read_begin :: proc() {
    pkg_report.found = make([dynamic]Pkg_Package, read_allocator(&pkg_search_read))
    read_job_start(&pkg_search_read, .Search, "xbps-query", "-Rs", text_string(&pkg_query))
}

pkg_take :: proc(figer: ^Figer, part: Pkg_Part, output: string, ran: bool) {
    if part == .Updates {
        pkg_report.updates_ran = ran
    }
    if !ran {
        return
    }
    text := output
    for line in strings.split_lines_iterator(&text) {
        switch part {
        case .Installed:
            if installed, ok := pkg_line_read(line, read_allocator(&pkg_read)); ok {
                installed.installed = true
                append(&pkg_report.installed, installed)
            }
        case .Manual:
            if name, ok := pkg_name_read(line); ok {
                pkg_report.manual[name] = {}
            }
        case .Held:
            if name, ok := pkg_name_read(line); ok {
                pkg_report.held[name] = {}
            }
        case .Orphans:
            if name, ok := pkg_name_read(line); ok {
                append(&pkg_report.orphans, name)
            }
        case .Updates:
            // "NAME-VERSION ACTION ARCH REPOSITORY ...": an update, or a package it brings in
            fields := strings.fields(line, context.temp_allocator)
            if len(fields) < 2 || fields[1] != "update" {
                continue
            }
            if name, version, ok := pkg_name_version(fields[0]); ok {
                allocator := read_allocator(&pkg_updates_read)
                pkg_report.updates[strings.clone(name, allocator)] = strings.clone(version, allocator)
            }
        case .Search:
            if found, ok := pkg_line_read(line, read_allocator(&pkg_search_read)); ok {
                append(&pkg_report.found, found)
            }
        }
    }
}

// `-l`'s "ii NAME-VERSION   description" and `-Rs`'s "[-] NAME-VERSION   description".
pkg_line_read :: proc(line: string, allocator: runtime.Allocator) -> (read: Pkg_Package, ok: bool) {
    _, _, rest := strings.partition(line, " ")
    pkgver, _, description := strings.partition(strings.trim_left_space(rest), " ")
    name, version := pkg_name_version(pkgver) or_return
    return {name = strings.clone(name, allocator), version = strings.clone(version, allocator), description = strings.clone(strings.trim_space(description), allocator)}, true
}

// `-m`, `-H` and `-O` give one NAME-VERSION a line.
pkg_name_read :: proc(line: string) -> (name: string, ok: bool) {
    name, _ = pkg_name_version(strings.trim_space(line)) or_return
    return strings.clone(name, read_allocator(&pkg_read)), true
}

// "NAME-VERSION_REVISION": a version holds no '-', so the name is all before the last one.
pkg_name_version :: proc(pkgver: string) -> (name, version: string, ok: bool) {
    cut := strings.last_index_byte(pkgver, '-')
    if cut <= 0 {
        return
    }
    return pkgver[:cut], pkgver[cut + 1:], true
}

pkg_show :: proc() {
    for &installed in pkg_report.installed {
        installed.manual = installed.name in pkg_report.manual
        installed.held = installed.name in pkg_report.held
    }
    slice.sort_by(pkg_report.installed[:], proc(first, second: Pkg_Package) -> bool { return first.name < second.name })
    pkg_installed = pkg_report.installed[:]
    pkg.orphans = pkg_orphans_line(pkg_report.orphans[:], read_allocator(&pkg_read))
    pkg_filter()
}

// When the read failed the CL says why.
pkg_updates_show :: proc() {
    allocator := read_allocator(&pkg_updates_read)
    switch {
    case !pkg_report.updates_ran:
        pkg.updates = "unknown"
    case len(pkg_report.updates) == 0:
        pkg.updates = "up to date"
    case:
        pkg.updates = fmt.aprintf("%d to update", len(pkg_report.updates), allocator = allocator)
    }
    pkg_updates = pkg_report.updates
    pkg_filter()
}

pkg_search_show :: proc() {
    pkg_found = pkg_report.found[:]
    pkg_filter()
}

// "3: foo, bar, baz"
pkg_orphans_line :: proc(names: []string, allocator: runtime.Allocator) -> string {
    if len(names) == 0 {
        return "none"
    }
    return fmt.aprintf("%d: %s", len(names), strings.join(names, ", ", context.temp_allocator), allocator = allocator)
}

// The rows for the query: with none, the updates, then the manual packages and the open ones, so
// a change never takes an open row away; else the installed ones with it in the name or
// description, then the repositories' others.
pkg_filter :: proc() {
    clear(&pkg.packages.items)
    pkg.packages.stale = true
    clear(&pkg_rows)
    virtual.arena_free_all(&pkg_labels)
    wanted := strings.to_lower(text_string(&pkg_query), context.temp_allocator)
    if wanted == "" {
        for installed in pkg_installed {
            if installed.name in pkg_updates {
                pkg_list(installed)
            }
        }
    }
    for installed in pkg_installed {
        if wanted == "" ? (installed.manual || pkg.packages.opened[installed.name]) && installed.name not_in pkg_updates : pkg_matches(installed, wanted) {
            pkg_list(installed)
        }
    }
    if len(wanted) >= PKG_SEARCH_LENGTH {
        for found in pkg_found {
            if !pkg_is_installed(found.name) && pkg_matches(found, wanted) {
                pkg_list(found)
            }
        }
    }
    // after the appends, which can move pkg_rows
    for &row in pkg_rows {
        append(&pkg.packages.items, Outline_Item{key = row.listed.name, label = pkg_label(row.listed), record = &row.form})
    }
}

pkg_list :: proc(listed: Pkg_Package) {
    append(&pkg_rows, Pkg_Row{listed, {installed = listed.installed, manual = listed.manual, held = listed.held}})
}

pkg_matches :: proc(candidate: Pkg_Package, wanted: string) -> bool {
    return strings.contains(strings.to_lower(candidate.name, context.temp_allocator), wanted) || strings.contains(strings.to_lower(candidate.description, context.temp_allocator), wanted)
}

pkg_is_installed :: proc(name: string) -> bool {
    _, found := slice.binary_search_by(pkg_installed, name, proc(installed: Pkg_Package, name: string) -> slice.Ordering { return slice.cmp(installed.name, name) })
    return found
}

// "● ripgrep · 15.2.0_1 → 16.0.0_1 · held · dependency · Fast search tool"
pkg_label :: proc(listed: Pkg_Package) -> string {
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, strings.concatenate({listed.installed ? "●" : "○", " ", listed.name}, context.temp_allocator))
    if version, updatable := pkg_updates[listed.name]; updatable {
        append(&parts, strings.concatenate({listed.version, " → ", version}, context.temp_allocator))
    } else {
        append(&parts, listed.version)
    }
    if listed.held {
        append(&parts, "held")
    }
    if listed.installed && !listed.manual {
        append(&parts, "dependency")
    }
    append(&parts, listed.description)
    return strings.join(parts[:], " · ", virtual.arena_allocator(&pkg_labels))
}
