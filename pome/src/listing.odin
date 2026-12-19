// The files view: one folder as oket lists it. A ".." row, then a row an entry:
// mode, size and date, then the name from NAME_COLUMN, a folder's ending in /. A row's name is
// read back from that column, and its rwx flags from the mode while the rest of its columns stand
// as drawn; other edits are ignored. A save applies the rows: flags changed are set, a name
// changed renames, a row marked trashed goes to the trash, a new row is made, a folder when its
// name ends in /. Moving into another folder is mv's. The listing stays where it was left, each
// folder's caret kept; an unedited one follows its folder.
package pome

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:time"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import "pear:helix"
import "pear:host"
import "pear:listing"
import "pear:operations"
import "pear:text"

ROWS_LINE :: 1  // after ..'s
NAME_COLUMN :: 36  // where every row's name starts, after its columns
PERMISSION_FLAGS :: [9]os.Permission_Flag{.Read_User, .Write_User, .Execute_User, .Read_Group, .Write_Group, .Execute_Group, .Read_Other, .Write_Other, .Execute_Other}
RWX :: "rwx"
SPOTS_MAX :: 64  // past it, the oldest folder's caret is forgotten
IGNORED_WAIT :: 100 * time.Millisecond  // git is mostly done in a few; past it, the rows show and what it ignores goes once it ends
IGNORED_SCRIPT :: "git check-ignore --stdin -z; cat > /dev/null"  // cat: git can end with names unread, and writing them then kills pome by SIGPIPE
WATCH_WAIT :: time.Millisecond
WATCHED_EVENTS :: linux.Inotify_Event_Mask{.CLOSE_WRITE, .MOVED_TO, .CREATE, .DELETE}  // ui.watch_add's

Row :: struct {
    name:      string,  // on disk; "" for a new row
    typed:     string,  // its name as last read from its line
    columns:   string,  // mode, size and date, as shown
    permissions, typed_permissions: os.Permissions,  // on disk; as last read from its mode
    garbled:   bool,  // its columns shifted and its name edited too, so where the name starts is lost
    is_folder: bool,
    ignored:   bool,  // by git
    is_new:    bool,
    trashed:   bool,
}

Files :: struct {
    listing:       text.Text,
    rows:          [dynamic]Row,  // folders first, then by name; a new row where it was made
    shown:         [dynamic]int,  // the rows shown: all, or all but what git ignores
    ignored_shown: bool,
    ignored_run:   host.Run,  // git check-ignore on the rows' names, in the folder it ran for
    ignored_running, ignored_again: bool,  // again: the rows were read while it ran
    watched:       linux.Wd,  // the listing's folder in pome's watch; 0 for none
    split:         bool,  // a row was split or joined, so lines no longer meet rows
    drawn:         [dynamic]string,  // each line as last rendered, for what an edit changed
    opened:        bool,
    back, forward: [dynamic]string,  // folders, the nearest last
    spots:         [dynamic][2]string,  // a folder and the name its caret was on, oldest first
}

// (hole listing-leave-unsaved :tags pome :sev gap) an edited listing cannot be left without a save or a reload; a small popup should ask, and let it be left with the edits unsaved.
// The listing goes to folder; where it was is kept for back. The problem, else "".
files_go :: proc(pome: ^Pome, folder: string) -> string {
    files := &pome.files
    here := ui.path_string(&files.listing.path)
    if files.opened && folder != here {
        if files_edited(pome) {
            return "save or reload the listing's edits first"
        }
        append(&files.back, strings.clone(here))
        strings_clear(&files.forward)
    }
    return files_show(pome, folder)
}

// Back goes to the folder the listing was in before, forward where back left; false when none.
files_step :: proc(pome: ^Pome, from, to: ^[dynamic]string) -> (problem: string, ok: bool) {
    files := &pome.files
    if len(from) == 0 {
        return "", false
    }
    if files_edited(pome) {
        return "save or reload the listing's edits first", false
    }
    folder := pop(from)
    defer delete(folder)
    append(to, strings.clone(ui.path_string(&files.listing.path)))
    return files_show(pome, folder), true
}

// The parent folder, its caret on the folder left.
files_up :: proc(pome: ^Pome) -> string {
    here := ui.path_string(&pome.files.listing.path)
    parent := filepath.dir(here)
    if parent == here {
        return "no folder above"
    }
    spot_keep(&pome.files, parent, filepath.base(here))
    return files_go(pome, parent)
}

// (hole listing-reload-name :tags pome :sev polish) reload is hard to find: F5 is not an intuitive bind, the op is files_reload, and the refusal to leave names neither.
// The folder read again, typed names, new rows and trash marks dropped.
files_reload :: proc(pome: ^Pome) -> string {
    return files_read(pome, false)
}

files_ignored_toggle :: proc(pome: ^Pome) {
    files_harvest(pome)
    pome.files.ignored_shown = !pome.files.ignored_shown
    files_refilter(&pome.files)
    files_render(pome, ROWS_LINE)
}

// A new row under the caret's, the caret in it, its mode a new file's; nothing while the caret
// is inside a name, short of its end.
files_row_new :: proc(pome: ^Pome) {
    files := &pome.files
    files_harvest(pome)
    at := 0
    if index, on_row := caret_row(pome); on_row {
        caret := text.caret(&files.listing)
        name_end := len(text.line_runes(files.listing.document, caret.line)) - (files.rows[index].is_folder ? 1 : 0)
        if caret.column != name_end {
            return
        }
        at = index + 1
    }
    permissions := umask_applied()
    inject_at(&files.rows, at, Row{is_new = true, permissions = permissions, typed_permissions = permissions})
    files_refilter(files)
    line := ROWS_LINE + (slice.linear_search(files.shown[:], at) or_else 0)
    files_render(pome, line)
}

// The caret's row marked to go to the trash on save, or unmarked; a new row just goes.
files_trash_toggle :: proc(pome: ^Pome) {
    files := &pome.files
    files_harvest(pome)
    index, on_row := caret_row(pome)
    if !on_row {
        return
    }
    line := text.caret(&files.listing).line
    if row := &files.rows[index]; row.is_new {
        row_free(row^)
        ordered_remove(&files.rows, index)
    } else {
        row.trashed = !row.trashed
    }
    files_refilter(files)
    files_render(pome, line)
}

// The listing read again once its folder changed, typed names and marks kept; and what git ignores
// left out once a slow check ends.
listings_follow :: proc(pome: ^Pome) {
    files := &pome.files
    if ui.watch_take(&pome.watch) && files.opened {
        files_read(pome, true)
    }
    if !ignored_take(files) {
        return
    }
    files_harvest(pome)
    if files.split {
        return  // rendering would drop the split line; the next read filters
    }
    line := text.caret(&files.listing).line
    index, on_row := caret_row(pome)
    files_refilter(files)
    if on_row {
        line = ROWS_LINE + (slice.linear_search(files.shown[:], index) or_else line - ROWS_LINE)
    }
    files_render(pome, line)
}

// The entry on the caret's line while files is shown: the folder above on .., else false.
listing_at_caret :: proc(pome: ^Pome) -> (path: string, ok: bool) {
    if pome.view != .Files {
        return
    }
    here := ui.path_string(&pome.files.listing.path)
    if text.caret(&pome.files.listing).line == ROWS_LINE - 1 {
        return filepath.dir(here), true
    }
    index := caret_row(pome) or_return
    row := pome.files.rows[index]
    if row.is_new {
        return
    }
    return filepath.join({here, row.name}, context.temp_allocator) or_else "", true
}

// The rows applied: trash, then renames, then the new ones made; then the folder read again.
// What to say, or the problem.
listing_save :: proc(pome: ^Pome) -> (said: string, ok: bool) {
    files := &pome.files
    files_harvest(pome)
    if files.split {
        return "not saved: a row was split or joined; f5 reads the listing again", false
    }
    for row in files.rows {
        if row.garbled {
            return "not saved: a row's columns and name were both edited; f5 reads the listing again", false
        }
    }
    folder := ui.path_string(&files.listing.path)
    trashed, from, to := make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator)
    made := make([dynamic]int, context.temp_allocator)  // rows
    for row, index in files.rows {
        if row.trashed {
            append(&trashed, path_in(folder, row.name))
            continue
        }
        if row.typed == (row.is_new ? "" : row.name) {
            continue
        }
        if problem := name_problem(row.typed); problem != "" {
            return fmt.tprintf("not saved: %s", problem), false
        }
        if row.is_new {
            append(&made, index)
        } else {
            append(&from, path_in(folder, row.name))
            append(&to, strings.trim_right(row.typed, "/"))
        }
    }
    defer files_read(pome, false)
    modes := 0
    for row in files.rows {
        if row.is_new || row.trashed || row.typed_permissions == row.permissions {
            continue
        }
        if problem := permissions_set(path_in(folder, row.name), row.typed_permissions); problem != nil {
            return fmt.tprintf("cannot set %s's mode: %s", row.name, os.error_string(problem)), false
        }
        modes += 1
    }
    if _, problem, done := operations.trash(trashed[:]); !done {
        return problem, false
    }
    if _, problem, done := operations.rename(from[:], to[:]); !done {
        return problem, false
    }
    for index in made {
        row := files.rows[index]
        path := path_in(folder, row.typed)
        if problem := entry_make(path, strings.has_suffix(row.typed, "/")); problem != nil {
            return fmt.tprintf("cannot make %s: %s", row.typed, os.error_string(problem)), false
        }
        if row.typed_permissions == row.permissions {
            continue
        }
        if problem := permissions_set(path, row.typed_permissions); problem != nil {
            return fmt.tprintf("cannot set %s's mode: %s", row.typed, os.error_string(problem)), false
        }
    }
    return fmt.tprintf("%d modes set, %d renamed, %d trashed, %d made", modes, len(from), len(trashed), len(made)), true
}

// Whether a name is typed, a row new or marked, since the folder was read.
files_edited :: proc(pome: ^Pome) -> bool {
    files_harvest(pome)
    if pome.files.split {
        return true
    }
    for row in pome.files.rows {
        if row.garbled || row.trashed || (row.is_new ? row.typed != "" : row.typed != row.name || row.typed_permissions != row.permissions) {
            return true
        }
    }
    return false
}

// folder shown, its caret where it was last left in it.
@(private = "file")
files_show :: proc(pome: ^Pome, folder: string) -> string {
    files := &pome.files
    if files.opened {
        if index, on_row := caret_row(pome); on_row {
            spot_keep(files, ui.path_string(&files.listing.path), files.rows[index].name)
        }
        ui.path_set(&files.listing.path, folder)
    } else {
        text.open_contents(&files.listing, folder, "")
        pome.texts_opened += 1
        files.listing.id = pome.texts_opened
        files.opened = true
    }
    folder_watch(pome, folder)
    if problem := rows_read(pome, false); problem != "" {
        return problem
    }
    line := ROWS_LINE
    for spot in files.spots {
        if spot[0] == folder {
            for index, shown_line in files.shown {
                if files.rows[index].name == spot[1] {
                    line = ROWS_LINE + shown_line
                }
            }
        }
    }
    files_render(pome, line)
    return ""
}

// Only the listing's folder is watched. ui.Watch only adds, so the folder left is removed here;
// the kernel reports the removal as an event, taken here so that it reads nothing again.
@(private = "file")
folder_watch :: proc(pome: ^Pome, folder: string) {
    events, files := pome.watch.events, &pome.files
    if events <= 0 {
        return
    }
    left := files.watched
    added, problem := linux.inotify_add_watch(events, strings.clone_to_cstring(folder, context.temp_allocator), WATCHED_EVENTS)
    files.watched = problem == .NONE ? added : 0
    if left == 0 || left == files.watched || linux.inotify_rm_watch(events, left) != .NONE {
        return
    }
    for start := time.tick_now(); !ui.watch_take(&pome.watch) && time.tick_since(start) < WATCH_WAIT; {
        time.sleep(20 * time.Microsecond)
    }
}

// The rows read and drawn again; the caret keeps its line.
@(private = "file")
files_read :: proc(pome: ^Pome, keep: bool) -> string {
    if problem := rows_read(pome, keep); problem != "" {
        return problem
    }
    files_render(pome, text.caret(&pome.files.listing).line)
    return ""
}

// The folder's entries as rows; with keep, each typed name and mark stays on its entry and new
// rows stay.
@(private = "file")
rows_read :: proc(pome: ^Pome, keep: bool) -> string {
    files := &pome.files
    folder := ui.path_string(&files.listing.path)
    entries, problem := listing.read(folder)
    if problem != nil {
        return fmt.tprintf("cannot list %s: %s", folder, os.error_string(problem))
    }
    if keep {
        files_harvest(pome)
    }
    old := files.rows
    files.rows = make([dynamic]Row, 0, len(entries))
    old_indices := make(map[string]int, context.temp_allocator)  // by name
    if keep {
        for row, index in old {
            if !row.is_new {
                old_indices[row.name] = index
            }
        }
    }
    now := time.now()
    for entry in entries {
        row := Row{name = strings.clone(entry.name), typed = strings.clone(entry.name), is_folder = entry.is_directory}
        row.columns, row.permissions = columns_of(path_in(folder, entry.name), now)
        row.typed_permissions = row.permissions
        if index, was_read := old_indices[entry.name]; was_read {
            kept := old[index]
            set_text(&row.typed, kept.typed)
            row.trashed = kept.trashed
            row.ignored = kept.ignored
            row.typed_permissions = kept.typed_permissions
        }
        append(&files.rows, row)
    }
    for row in old {
        if keep && row.is_new {
            append(&files.rows, Row{is_new = true, typed = strings.clone(row.typed), permissions = row.permissions, typed_permissions = row.typed_permissions})
        }
        row_free(row)
    }
    delete(old)
    ignored_find(files)
    files_refilter(files)
    return ""
}

// Each line read back: each shown row's name. A row whose columns after the mode
// stand as drawn takes what is from NAME_COLUMN on; else one edited only before NAME_COLUMN keeps
// its name, and one edited across it is garbled: its name's start is lost. A line split or joined leaves the rows as they were.
@(private = "file")
files_harvest :: proc(pome: ^Pome) {
    files := &pome.files
    lines := strings.split_lines(strings.trim_suffix(text.contents(&files.listing), "\n"), context.temp_allocator)
    files.split = len(lines) != ROWS_LINE + len(files.shown)
    if files.split {
        return
    }
    for index, shown_line in files.shown {
        now := utf8.string_to_runes(lines[ROWS_LINE + shown_line], context.temp_allocator)
        was := utf8.string_to_runes(files.drawn[ROWS_LINE + shown_line], context.temp_allocator)
        same_start, same_end := 0, 0
        for same_start < min(len(now), len(was)) && now[same_start] == was[same_start] {
            same_start += 1
        }
        for same_end < min(len(now), len(was)) - same_start && now[len(now) - 1 - same_end] == was[len(was) - 1 - same_end] {
            same_end += 1
        }
        if permissions, read := permissions_read(now, was); read {
            files.rows[index].typed_permissions = permissions
        }
        row := &files.rows[index]
        row.garbled = false
        switch {
        case columns_intact(now, was):
        case same_start < NAME_COLUMN && max(len(was), len(now)) - same_end <= NAME_COLUMN:
            continue
        case:
            row.garbled = true
            continue
        }
        name := utf8.runes_to_string(now[NAME_COLUMN:], context.temp_allocator)
        if files.rows[index].is_folder {
            name = strings.trim_suffix(name, "/")
        }
        set_text(&row.typed, name)
    }
}

// Whether the columns after the mode, size to the name's start, stand as drawn: nothing shifted.
@(private = "file")
columns_intact :: proc(now, was: []rune) -> bool {
    return len(now) >= NAME_COLUMN && len(was) >= NAME_COLUMN && slice.equal(now[10:NAME_COLUMN], was[10:NAME_COLUMN])
}

// The rwx flags of a row's mode, while its kind and the columns after the mode are as drawn and
// each slot holds its letter or -.
@(private = "file")
permissions_read :: proc(now, was: []rune) -> (permissions: os.Permissions, ok: bool) {
    if !columns_intact(now, was) || now[0] != was[0] || (was[0] != 'd' && was[0] != '-') {
        return
    }
    letters := RWX
    for flag, slot in PERMISSION_FLAGS {
        switch now[1 + slot] {
        case rune(letters[slot % 3]): permissions += {flag}
        case '-':
        case: return
        }
    }
    return permissions, true
}

@(private = "file")
files_refilter :: proc(files: ^Files) {
    clear(&files.shown)
    for row, index in files.rows {
        if row.is_new || files.ignored_shown || !row.ignored {
            append(&files.shown, index)
        }
    }
}

// The rows as text; the caret at the end of line.
@(private = "file")
files_render :: proc(pome: ^Pome, line: int) {
    files := &pome.files
    builder := strings.builder_make(context.temp_allocator)
    fmt.sbprintln(&builder, "..")
    for index in files.shown {
        row := files.rows[index]
        columns := row.columns
        switch {
        case row.trashed: columns = columns_text("trash", "", "")
        case row.is_new: columns = columns_text(mode_text('-', row.typed_permissions), "", "")
        case: columns = strings.concatenate({mode_text(columns[0], row.typed_permissions), columns[10:]}, context.temp_allocator)
        }
        fmt.sbprintln(&builder, columns, row.typed, row.is_folder ? "/" : "", sep = "")
    }
    contents := strings.to_string(builder)
    text.contents_replace(&files.listing, contents)
    strings_clear(&files.drawn)
    for drawn_line in strings.split_lines(strings.trim_suffix(contents, "\n"), context.temp_allocator) {
        append(&files.drawn, strings.clone(drawn_line))
    }
    files.split = false
    line_end_go(files, line)
}

// The caret to the end of the row above or below: where oket's up and down put it. The view
// scrolls only to keep it shown.
files_row_step :: proc(pome: ^Pome, step: int) {
    listing := &pome.files.listing
    text.move(listing, step < 0 ? .Up : .Down)
    text.move(listing, .Line_End)
    if folder_row(&pome.files) {
        text.move(listing, .Left)
    }
}

// The caret to the end of line's name, before a folder's /.
@(private = "file")
line_end_go :: proc(files: ^Files, line: int) {
    text.go_to(&files.listing, {clamp(line, 0, ROWS_LINE + len(files.shown) - 1), max(int)})
    if folder_row(files) {
        text.move(&files.listing, .Left)
    }
    files.listing.moved = true
}

// Whether the caret's line is a folder's row, which ends in /.
@(private = "file")
folder_row :: proc(files: ^Files) -> bool {
    shown_line := text.caret(&files.listing).line - ROWS_LINE
    return shown_line >= 0 && shown_line < len(files.shown) && files.rows[files.shown[shown_line]].is_folder
}

// The paths of the entries on every line a selection or caret is on. Temp-allocated.
files_selection :: proc(pome: ^Pome) -> []string {
    files := &pome.files
    document := files.listing.document
    folder := ui.path_string(&files.listing.path)
    paths := make([dynamic]string, context.temp_allocator)
    last := -1  // the shown line last taken, as ranges are sorted
    for index in 0 ..< helix.range_count(document) {
        range := helix.range(document, index)
        first := helix.line_of(document, int(min(range.anchor, range.head))) - ROWS_LINE
        past := helix.line_of(document, int(max(range.anchor, range.head))) - ROWS_LINE + 1
        for shown_line in max(first, last + 1, 0) ..< min(past, len(files.shown)) {
            if row := files.rows[files.shown[shown_line]]; !row.is_new {
                append(&paths, path_in(folder, row.name))
            }
            last = shown_line
        }
    }
    return paths[:]
}

// The row the caret's line shows, if it shows one.
@(private = "file")
caret_row :: proc(pome: ^Pome) -> (index: int, ok: bool) {
    files := &pome.files
    shown_line := text.caret(&files.listing).line - ROWS_LINE
    if shown_line < 0 || shown_line >= len(files.shown) {
        return
    }
    return files.shown[shown_line], true
}

// Mode, size and date as ls -la has them; a date past 180 days, or ahead, with its year.
@(private = "file")
columns_of :: proc(path: string, now: time.Time) -> (columns: string, permissions: os.Permissions) {
    status: linux.Stat
    if linux.stat(strings.clone_to_cstring(path, context.temp_allocator), &status) != .NONE {
        return strings.clone(columns_text("?", "", "")), {}
    }
    permissions = transmute(os.Permissions)transmute(u32)status.mode & os.Permissions_All
    seconds := libc.time_t(status.mtime.time_sec)
    age := time.diff(time.unix(i64(status.mtime.time_sec), i64(status.mtime.time_nsec)), now)
    format: cstring = age < 180 * 24 * time.Hour && age > -time.Minute ? "%b %e %H:%M" : "%b %e  %Y"
    date: [32]u8
    length := libc.strftime(raw_data(date[:]), len(date), format, libc.localtime(&seconds))
    kind: u8 = linux.S_ISDIR(status.mode) ? 'd' : '-'
    return strings.clone(columns_text(mode_text(kind, permissions), size_text(i64(status.size)), string(date[:length]))), permissions
}

// A mode as ls -la shows it: kind, then each rwx slot's letter or -. Temp-allocated.
@(private = "file")
mode_text :: proc(kind: u8, permissions: os.Permissions) -> string {
    letters := RWX
    mode := make([]u8, 10, context.temp_allocator)
    mode[0] = kind
    for flag, slot in PERMISSION_FLAGS {
        mode[1 + slot] = flag in permissions ? letters[slot % 3] : '-'
    }
    return string(mode)
}

// As ls -h: bytes under 1024, else K, M, G or T of 1024, with a decimal under 10, rounded up.
@(private = "file")
size_text :: proc(bytes: i64) -> string {
    if bytes < 1024 {
        return fmt.tprint(bytes)
    }
    size := f64(bytes)
    unit := 0
    for size >= 1024 && unit < 4 {
        size /= 1024
        unit += 1
    }
    LETTERS := [4]string{"K", "M", "G", "T"}
    if tenths := math.ceil(size * 10); tenths < 100 {
        return fmt.tprintf("%.1f%s", tenths / 10, LETTERS[unit - 1])
    }
    return fmt.tprintf("%d%s", i64(math.ceil(size)), LETTERS[unit - 1])
}

// Temp-allocated.
@(private = "file")
columns_text :: proc(mode, size, date: string) -> string {
    return fmt.tprintf("%-10s %9s  %-12s  ", mode, size, date)
}

// "" for a name a row can take: not empty, and a / only at its end.
@(private = "file")
name_problem :: proc(name: string) -> string {
    switch slash := strings.index_byte(name, '/'); {
    case strings.trim_right(name, "/") == "":
        return "a name is empty"
    case slash >= 0 && slash < len(name) - 1:
        return fmt.tprintf("%s: a name has a / only at its end; mv moves", name)
    }
    return ""
}

@(private = "file")
spot_keep :: proc(files: ^Files, folder, name: string) {
    for spot, index in files.spots {
        if spot[0] == folder {
            delete(spot[0])
            delete(spot[1])
            ordered_remove(&files.spots, index)
            break
        }
    }
    if len(files.spots) == SPOTS_MAX {
        delete(files.spots[0][0])
        delete(files.spots[0][1])
        ordered_remove(&files.spots, 0)
    }
    append(&files.spots, [2]string{strings.clone(folder), strings.clone(name)})
}

@(private = "file")
path_in :: proc(folder, name: string) -> string {
    return filepath.join({folder, strings.trim_right(name, "/")}, context.temp_allocator) or_else ""
}

@(private = "file")
set_text :: proc(held: ^string, value: string) {
    delete(held^)
    held^ = strings.clone(value)
}

@(private = "file")
row_free :: proc(row: Row) {
    delete(row.name)
    delete(row.typed)
    delete(row.columns)
}

strings_clear :: proc(held: ^[dynamic]string) {
    for each in held {
        delete(each)
    }
    clear(held)
}

// The rwx flags a new file gets: 0666 less the umask.
@(private = "file")
umask_applied :: proc() -> os.Permissions {
    mask := linux.umask({})
    linux.umask(mask)
    return transmute(os.Permissions)(u32(0o666) & ~transmute(u32)mask)
}

// path's rwx flags set to permissions; setuid, setgid and sticky, which a row does not show, kept.
@(private = "file")
permissions_set :: proc(path: string, permissions: os.Permissions) -> os.Error {
    name := strings.clone_to_cstring(path, context.temp_allocator)
    status: linux.Stat
    if problem := linux.stat(name, &status); problem != .NONE {
        return problem
    }
    mode := transmute(u32)status.mode & ~u32(0o777) | transmute(u32)permissions
    if problem := linux.chmod(name, transmute(linux.Mode)mode); problem != .NONE {
        return problem
    }
    return nil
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

// The rows git ignores marked, if it says which within IGNORED_WAIT; else ignored_take marks them
// later. One git runs at a time.
@(private = "file")
ignored_find :: proc(files: ^Files) {
    folder := ui.path_string(&files.listing.path)
    if !in_repository(folder) {
        files.ignored_again = false
        for &row in files.rows {
            row.ignored = false
        }
        return
    }
    if files.ignored_running {
        files.ignored_again = true
    } else {
        ignored_start(files, folder)
    }
    for start := time.tick_now(); files.ignored_running && time.tick_since(start) < IGNORED_WAIT; {
        ignored_take(files)
        time.sleep(200 * time.Microsecond)
    }
}

@(private = "file")
ignored_start :: proc(files: ^Files, folder: string) {
    names := make([dynamic]string, context.temp_allocator)
    for row in files.rows {
        if !row.is_new {
            append(&names, row.name)
        }
    }
    if len(names) == 0 {
        return
    }
    files.ignored_run = {}
    files.ignored_running = true
    host.run_start(&files.ignored_run, host.Shell_Work(strings.clone(IGNORED_SCRIPT)), IGNORED_SCRIPT, strings.join(names[:], "\x00", context.temp_allocator), folder)
}

// The rows marked as an ended check found them, and the next check started if one is due; true
// when a mark changed.
@(private = "file")
ignored_take :: proc(files: ^Files) -> (changed: bool) {
    run := &files.ignored_run
    if !files.ignored_running || !host.run_done(run) {
        return
    }
    files.ignored_running = false
    folder := ui.path_string(&files.listing.path)
    if ui.path_string(&run.folder) == folder {
        ignored := make(map[string]bool, context.temp_allocator)
        for name in strings.split(string(run.output), "\x00", context.temp_allocator) {
            ignored[name] = true
        }
        for &row in files.rows {
            if !row.is_new && row.ignored != (row.name in ignored) {
                row.ignored = !row.ignored
                changed = true
            }
        }
    }
    host.run_free(run)
    if files.ignored_again {
        files.ignored_again = false
        ignored_start(files, folder)
    }
    return
}

// Whether folder or one above holds a .git, so git is not run where it ignores nothing.
@(private = "file")
in_repository :: proc(folder: string) -> bool {
    at := folder
    for {
        if os.exists(path_in(at, ".git")) {
            return true
        }
        parent := filepath.dir(at)
        if parent == at {
            return false
        }
        at = parent
    }
}
