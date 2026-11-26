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
import ui "../../libsc2ui/src"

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

Pkg_Update :: struct {
    name, version: string,  // the version the update brings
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
    manual:      [dynamic]string,
    held:        [dynamic]string,
    orphans:     [dynamic]string,
    updates:     [dynamic]Pkg_Update,
    updates_ran: bool,
    found:       [dynamic]Pkg_Package,
}

pkg: Pkg = {updates = "reading", orphans = "reading"}
pkg_read := Read(Pkg_Part){begin = pkg_read_begin, take = pkg_take, show = pkg_show}
pkg_updates_read := Read(Pkg_Part){begin = pkg_updates_read_begin, take = pkg_take, show = pkg_updates_show}
pkg_search_read := Read(Pkg_Part){begin = pkg_search_read_begin, take = pkg_take, show = pkg_search_show}
pkg_report: Pkg_Report
pkg_installed: []Pkg_Package    // of the read shown, sorted by name
pkg_updates: []Pkg_Update       // of the updates read shown
pkg_found: []Pkg_Package        // of the search shown, for a query that may be older
pkg_listed: [dynamic]Pkg_Package  // in the order of the outline's items
pkg_items: [dynamic]Pkg_Item      // the listed ones' forms
pkg_labels: virtual.Arena         // the items' labels, until the next filter
pkg_open: map[string]bool         // by name, so it outlives a read and a query
pkg_query: string
pkg_watch: ui.Watch
pkg_read_started: bool

@(init)
pkg_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"pkg", paged(pkg_page, &pkg, pkg_fill, pkg_act)})
}

pkg_fill :: proc(figer: ^Figer, query: string) {
    if !pkg_read_started {
        pkg_read_started = true
        pkg.packages.form = pkg_item_page.controls
        ui.watch_open(&pkg_watch)
        ui.watch_add(&pkg_watch, PKG_DATABASE)
        read_start(&pkg_read)
        read_start(&pkg_updates_read)
    }
    if ui.watch_take(&pkg_watch) {
        read_start(&pkg_read)
        read_start(&pkg_updates_read)
    }
    read_end(figer, &pkg_read)
    read_end(figer, &pkg_updates_read)
    read_end(figer, &pkg_search_read)
    if query != pkg_query {
        delete(pkg_query)
        pkg_query = strings.clone(query)
        pkg.packages.cursor = 0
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
        name := pkg_listed[event.row].name
        open := !pkg_open[name]
        if name not_in pkg_open {
            name = strings.clone(name)
        }
        pkg_open[name] = open
        pkg.packages.items[event.row].open = open
    case Item_Change:
        chosen := pkg_listed[event.row]
        item := pkg_items[event.row]
        switch event.name {
        case "installed":
            if item.installed {
                read_change_start_as_root(&pkg_read, "xbps-install", "-y", "--", chosen.name)
            } else {
                read_change_start_as_root(&pkg_read, "xbps-remove", "-Ry", "--", chosen.name)
            }
        case "manual":
            pkg_mark(figer, chosen, item.manual ? "manual" : "auto")
        case "held":
            pkg_mark(figer, chosen, item.held ? "hold" : "unhold")
        }
    case Item_Press:
        chosen := pkg_listed[event.row]
        if quoted, ok := terminal_quote(chosen.name); ok {
            run(figer, strings.concatenate({chosen.installed ? "xbps-query -f " : "xbps-query -Rf ", quoted}, context.temp_allocator))
        } else {
            say(figer, "this name holds a control character, so it cannot be typed in the terminal")
        }
    }
}

// xbps-pkgdb's mark; only an installed package has one.
pkg_mark :: proc(figer: ^Figer, chosen: Pkg_Package, mode: string) {
    if !chosen.installed {
        say(figer, strings.concatenate({chosen.name, " is not installed"}, context.temp_allocator))
        pkg_filter()
        return
    }
    read_change_start_as_root(&pkg_read, "xbps-pkgdb", "-m", mode, "--", chosen.name)
}

// (hole pkg-pacman :tags figer :sev gap) pkg drives xbps only; on a system with pacman and no xbps every read fails.
pkg_read_begin :: proc() {
    allocator := read_allocator(&pkg_read)
    pkg_report.installed = make([dynamic]Pkg_Package, allocator)
    pkg_report.manual = make([dynamic]string, allocator)
    pkg_report.held = make([dynamic]string, allocator)
    pkg_report.orphans = make([dynamic]string, allocator)
    read_job_start(&pkg_read, .Installed, "xbps-query", "-l")
    read_job_start(&pkg_read, .Manual, "xbps-query", "-m")
    read_job_start(&pkg_read, .Held, "xbps-query", "-H")
    read_job_start(&pkg_read, .Orphans, "xbps-query", "-O")
}

// The repositories' index in memory, fresh each time, so it needs no root.
pkg_updates_read_begin :: proc() {
    pkg_report.updates = make([dynamic]Pkg_Update, read_allocator(&pkg_updates_read))
    pkg_report.updates_ran = false
    read_job_start(&pkg_updates_read, .Updates, "xbps-install", "-Mun")
}

pkg_search_read_begin :: proc() {
    pkg_report.found = make([dynamic]Pkg_Package, read_allocator(&pkg_search_read))
    read_job_start(&pkg_search_read, .Search, "xbps-query", "-Rs", pkg_query)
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
            pkg_name_take(&pkg_report.manual, line)
        case .Held:
            pkg_name_take(&pkg_report.held, line)
        case .Orphans:
            pkg_name_take(&pkg_report.orphans, line)
        case .Updates:
            // "NAME-VERSION ACTION ARCH REPOSITORY ...": an update, or a package it brings in
            fields := strings.fields(line, context.temp_allocator)
            if len(fields) < 2 || fields[1] != "update" {
                continue
            }
            if name, version, ok := pkg_name_version(fields[0]); ok {
                allocator := read_allocator(&pkg_updates_read)
                append(&pkg_report.updates, Pkg_Update{strings.clone(name, allocator), strings.clone(version, allocator)})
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
pkg_name_take :: proc(names: ^[dynamic]string, line: string) {
    if name, _, ok := pkg_name_version(strings.trim_space(line)); ok {
        append(names, strings.clone(name, read_allocator(&pkg_read)))
    }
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
        installed.manual = slice.contains(pkg_report.manual[:], installed.name)
        installed.held = slice.contains(pkg_report.held[:], installed.name)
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
    pkg_updates = pkg_report.updates[:]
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
    clear(&pkg_listed)
    clear(&pkg_items)
    virtual.arena_free_all(&pkg_labels)
    wanted := strings.to_lower(pkg_query, context.temp_allocator)
    for installed in pkg_installed {
        if _, updatable := pkg_update_find(installed.name); wanted == "" && updatable {
            pkg_list(installed)
        }
    }
    for installed in pkg_installed {
        _, updatable := pkg_update_find(installed.name)
        if wanted == "" ? (installed.manual || pkg_open[installed.name]) && !updatable : pkg_matches(installed, wanted) {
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
    // after the appends, which can move pkg_items
    for listed, index in pkg_listed {
        append(&pkg.packages.items, Outline_Item{pkg_label(listed), pkg_open[listed.name], &pkg_items[index]})
    }
}

pkg_list :: proc(listed: Pkg_Package) {
    append(&pkg_listed, listed)
    append(&pkg_items, Pkg_Item{installed = listed.installed, manual = listed.manual, held = listed.held})
}

pkg_matches :: proc(candidate: Pkg_Package, wanted: string) -> bool {
    return strings.contains(strings.to_lower(candidate.name, context.temp_allocator), wanted) || strings.contains(strings.to_lower(candidate.description, context.temp_allocator), wanted)
}

pkg_is_installed :: proc(name: string) -> bool {
    _, found := slice.binary_search_by(pkg_installed, name, proc(installed: Pkg_Package, name: string) -> slice.Ordering { return slice.cmp(installed.name, name) })
    return found
}

pkg_update_find :: proc(name: string) -> (version: string, found: bool) {
    for update in pkg_updates {
        if update.name == name {
            return update.version, true
        }
    }
    return
}

// "● ripgrep · 15.2.0_1 → 16.0.0_1 · held · dependency · Fast search tool"
pkg_label :: proc(listed: Pkg_Package) -> string {
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, strings.concatenate({listed.installed ? "●" : "○", " ", listed.name}, context.temp_allocator))
    if version, updatable := pkg_update_find(listed.name); updatable {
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
