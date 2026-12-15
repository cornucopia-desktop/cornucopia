// The files view: one folder as oket lists it. A filter row, a ".." row, then a row an entry:
// mode, size and date, then the name from NAME_COLUMN, a folder's ending in /. A row's name is
// read back from that column, so edits to the rest are ignored. A save applies the rows: a name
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
import "core:time"
import "core:unicode/utf8"
import ui "libs:libsc2ui/src"
import "pear:listing"
import "pear:operations"
import "pear:text"

ROWS_LINE :: 2  // the filter's line, then ..'s, then the rows
NAME_COLUMN :: 36  // where every row's name starts, after its columns
SPOTS_MAX :: 64  // past it, the oldest folder's caret is forgotten

Row :: struct {
    name:      string,  // on disk; "" for a new row
    typed:     string,  // its name as last read from its line
    columns:   string,  // mode, size and date, as shown
    is_folder: bool,
    is_new:    bool,
    trashed:   bool,
}

Files :: struct {
    listing:       text.Text,
    rows:          [dynamic]Row,  // folders first, then by name; a new row where it was made
    shown:         [dynamic]int,  // the rows the filter keeps
    filter:        string,
    dotfiles_out:  bool,
    split:         bool,  // a row was split or joined, so lines no longer meet rows
    drawn:         [dynamic]string,  // each line as last rendered, for what an edit changed
    opened:        bool,
    back, forward: [dynamic]string,  // folders, the nearest last
    spots:         [dynamic][2]string,  // a folder and the name its caret was on, oldest first
}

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

// The folder read again, typed names, new rows and trash marks dropped.
files_reload :: proc(pome: ^Pome) -> string {
    return files_read(pome, false)
}

files_dotfiles_toggle :: proc(pome: ^Pome) {
    files_harvest(pome)
    pome.files.dotfiles_out = !pome.files.dotfiles_out
    files_refilter(&pome.files)
    files_render(pome, ROWS_LINE)
}

// The caret on the filter.
files_filter_focus :: proc(pome: ^Pome) {
    files_render(pome, 0)
}

files_filter_clear :: proc(pome: ^Pome) {
    files_harvest(pome)
    if pome.files.filter == "" {
        return
    }
    set_text(&pome.files.filter, "")
    files_refilter(&pome.files)
    files_render(pome, ROWS_LINE)
}

// A new row under the caret's, the caret in it.
files_row_new :: proc(pome: ^Pome) {
    files := &pome.files
    files_harvest(pome)
    at := 0
    if index, on_row := caret_row(pome); on_row {
        at = index + 1
    }
    inject_at(&files.rows, at, Row{is_new = true})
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

// Each frame: the rows the filter keeps, once it changed.
files_take :: proc(pome: ^Pome) {
    files := &pome.files
    if !files.opened {
        return
    }
    filter_before := strings.clone(files.filter, context.temp_allocator)
    files_harvest(pome)
    if files.filter != filter_before {
        files_refilter(files)
        files_render(pome, 0)
    }
}

// The listing read again once its folder changed, typed names and marks kept.
listings_follow :: proc(pome: ^Pome) {
    if ui.watch_take(&pome.watch) && pome.files.opened {
        files_read(pome, true)
    }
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
    folder := ui.path_string(&files.listing.path)
    trashed, from, to, made := make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator), make([dynamic]string, context.temp_allocator)
    for row in files.rows {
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
            append(&made, row.typed)
        } else {
            append(&from, path_in(folder, row.name))
            append(&to, strings.trim_right(row.typed, "/"))
        }
    }
    defer files_read(pome, false)
    if _, problem, done := operations.trash(trashed[:]); !done {
        return problem, false
    }
    if _, problem, done := operations.rename(from[:], to[:]); !done {
        return problem, false
    }
    for name in made {
        if problem := entry_make(path_in(folder, name), strings.has_suffix(name, "/")); problem != nil {
            return fmt.tprintf("cannot make %s: %s", name, os.error_string(problem)), false
        }
    }
    return fmt.tprintf("%d renamed, %d trashed, %d made", len(from), len(trashed), len(made)), true
}

// Whether a name is typed, a row new or marked, since the folder was read.
files_edited :: proc(pome: ^Pome) -> bool {
    files_harvest(pome)
    if pome.files.split {
        return true
    }
    for row in pome.files.rows {
        if row.trashed || (row.is_new ? row.typed != "" : row.typed != row.name) {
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
    set_text(&files.filter, "")
    if problem := files_read(pome, false); problem != "" {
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
    ui.watch_add(&pome.watch, folder)
    return ""
}

// The folder's entries as rows; with keep, each typed name and mark stays on its entry and new
// rows stay. The caret keeps its line.
@(private = "file")
files_read :: proc(pome: ^Pome, keep: bool) -> string {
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
    files.rows = make([dynamic]Row)
    for entry in entries {
        row := Row{name = strings.clone(entry.name), columns = columns_of(folder, entry.name), is_folder = entry.is_directory}
        row.typed = strings.clone(entry.name)
        for &kept in old {
            if keep && !kept.is_new && kept.name == entry.name {
                set_text(&row.typed, kept.typed)
                row.trashed = kept.trashed
            }
        }
        append(&files.rows, row)
    }
    for row in old {
        if keep && row.is_new {
            append(&files.rows, Row{is_new = true, typed = strings.clone(row.typed)})
        }
        row_free(row)
    }
    delete(old)
    files_refilter(files)
    files_render(pome, text.caret(&files.listing).line)
    return ""
}

// Each line read back: the filter's, then each shown row's name. A row edited only before
// NAME_COLUMN keeps its name; one edited only after it takes what is there; one edited across it
// takes all from the first change. A line split or joined leaves the rows as they were.
@(private = "file")
files_harvest :: proc(pome: ^Pome) {
    files := &pome.files
    lines := strings.split_lines(strings.trim_suffix(text.contents(&files.listing), "\n"), context.temp_allocator)
    files.split = len(lines) != ROWS_LINE + len(files.shown)
    if files.split {
        return
    }
    set_text(&files.filter, lines[0])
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
        if same_start < NAME_COLUMN && max(len(was), len(now)) - same_end <= NAME_COLUMN {
            continue
        }
        name := utf8.runes_to_string(now[min(same_start, NAME_COLUMN):], context.temp_allocator)
        if files.rows[index].is_folder {
            name = strings.trim_suffix(name, "/")
        }
        set_text(&files.rows[index].typed, name)
    }
}

@(private = "file")
files_refilter :: proc(files: ^Files) {
    clear(&files.shown)
    for row, index in files.rows {
        name := row.is_new ? row.typed : row.name
        if row.is_new || (!files.dotfiles_out || !strings.has_prefix(name, ".")) && strings.contains(name, files.filter) {
            append(&files.shown, index)
        }
    }
}

// The rows as text; the caret at the end of line.
@(private = "file")
files_render :: proc(pome: ^Pome, line: int) {
    files := &pome.files
    builder := strings.builder_make(context.temp_allocator)
    fmt.sbprintln(&builder, files.filter)
    fmt.sbprintln(&builder, "..")
    for index in files.shown {
        row := files.rows[index]
        columns := row.columns
        switch {
        case row.trashed: columns = columns_text("trash", "", "")
        case row.is_new: columns = columns_text("new", "", "")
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
}

@(private = "file")
line_end_go :: proc(files: ^Files, line: int) {
    text.go_to(&files.listing, {clamp(line, 0, ROWS_LINE + len(files.shown) - 1), max(int)})
    files.listing.moved = true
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
columns_of :: proc(folder, name: string) -> string {
    info, problem := os.stat(path_in(folder, name), context.temp_allocator)
    if problem != nil {
        return strings.clone(columns_text("?", "", ""))
    }
    RWX := [3]u8{'r', 'w', 'x'}
    mode: [10]u8 = '-'
    if info.type == .Directory {
        mode[0] = 'd'
    }
    for flag, index in ([9]os.Permission_Flag{.Read_User, .Write_User, .Execute_User, .Read_Group, .Write_Group, .Execute_Group, .Read_Other, .Write_Other, .Execute_Other}) {
        if flag in info.mode {
            mode[index + 1] = RWX[index % 3]
        }
    }
    seconds := libc.time_t(time.to_unix_seconds(info.modification_time))
    age := time.diff(info.modification_time, time.now())
    format: cstring = age < 180 * 24 * time.Hour && age > -time.Minute ? "%b %e %H:%M" : "%b %e  %Y"
    date: [32]u8
    length := libc.strftime(raw_data(date[:]), len(date), format, libc.localtime(&seconds))
    return strings.clone(columns_text(string(mode[:]), size_text(info.size), string(date[:length])))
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

@(private = "file")
strings_clear :: proc(held: ^[dynamic]string) {
    for each in held {
        delete(each)
    }
    clear(held)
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
