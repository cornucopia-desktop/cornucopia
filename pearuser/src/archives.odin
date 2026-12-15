// A listing goes into an archive once it is read. A file opened inside one is extracted first,
// each into a folder of its own under the temp folder, then opened from there; that folder goes
// once no tab is in it. A password, once given, is kept for the archive while pearuser runs.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ui "libs:libsc2ui/src"
import "archive"
import "hz"
import "listing"
import "terminal"
import "host"

EXTRACTION_WARNING :: 500 * 1000 * 1000  // bytes; past it a popup asks first

// A read for a tab's listing, which must still show from when it lands.
Archive_Read :: struct {
    read: archive.Read,
    tab:  Tab_Number,
    from: ui.Path,
}

// The tab's listing, at from, goes into the archive at path once it is read.
archive_open :: proc(pearuser: ^Pearuser, tab: Tab_Number, from, path: string) {
    pending, taken := host.slot_take(&pearuser.archive_reads)
    if !taken {
        host.say(pearuser, fmt.tprintf("not read: %d archives are being read", host.JOBS_MAX))
        return
    }
    host.say(pearuser, fmt.tprintf("reading %s…", filepath.base(path)))
    pending.tab = tab
    ui.path_set(&pending.from, from)
    archive.read_start(&pending.read, path, password_held(pearuser, path))
}

// Lands each read; each frame.
archive_reads_take :: proc(pearuser: ^Pearuser) {
    for pending in host.slots_used(&pearuser.archive_reads) {
        if !archive.read_done(&pending.read) {
            continue
        }
        defer {
            archive.read_free(&pending.read)
            host.slot_give(&pearuser.archive_reads, pending)
        }
        path, from := ui.path_string(&pending.read.path), ui.path_string(&pending.from)
        problem := pending.read.problem
        if password_wanted(problem) && !host.popup_up(pearuser) {
            password_ask(pearuser, path, problem, Read_Retry{pending.tab, pending.from})
            continue
        }
        if problem != .None {
            host.say(pearuser, archive.refusal(&pending.read))
            continue
        }
        host.message_clear(pearuser)
        index, open := tab_numbered(pearuser, pending.tab)
        if !open {
            continue
        }
        if shown, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing && ui.path_string(&shown.directory) == from {
            listing.archive_enter(shown, path, hz.items_clone(pending.read.items), path)
        }
    }
}

// path is a file inside the archive; past EXTRACTION_WARNING bytes, a popup asks first.
extraction_ask :: proc(pearuser: ^Pearuser, contents: listing.Archive_Contents, path: string) {
    inner := archive.inner_path(contents.file, path)
    for item in contents.items {
        if item.path == inner && item.size > EXTRACTION_WARNING {
            if popup_refused(pearuser) {
                return
            }
            pearuser.question = Size_Question{ui.path_of(contents.file), ui.path_of(path), item.size}
            return
        }
    }
    extraction_start(pearuser, contents.file, path)
}

// path is a file inside the archive at archive_path.
extraction_start :: proc(pearuser: ^Pearuser, archive_path, path: string) {
    folder, problem := extraction_folder_make(pearuser)
    if problem != nil {
        host.say(pearuser, fmt.tprintf("cannot make a folder to extract into: %s", os.error_string(problem)))
        return
    }
    extraction, taken := host.slot_take(&pearuser.extractions)
    if !taken {
        os.remove(folder)
        host.say(pearuser, fmt.tprintf("not extracted: %d extractions are running", host.JOBS_MAX))
        return
    }
    host.say(pearuser, fmt.tprintf("extracting %s…", filepath.base(path)))
    archive.extraction_start(extraction, archive_path, path, folder, password_held(pearuser, archive_path))
}

// path, inside the archive at file, opened as enter opens it: a folder in a new listing tab, a
// file extracted, then opened. A listing must hold the archive.
archive_path_open :: proc(pearuser: ^Pearuser, file, path: string) -> (problem: string, ok: bool) {
    contents, is_directory, problem_found, found := archive_entry_find(pearuser, file, path)
    if !found {
        return problem_found, false
    }
    if !is_directory {
        extraction_ask(pearuser, contents, path)
        return "", true
    }
    shown: listing.Listing
    listing.open(&shown, filepath.dir(file))
    listing.archive_enter(&shown, file, hz.items_clone(contents.items), path)
    tab_add(pearuser, shown)
    return "", true
}

// The listing goes to folder, inside the archive at file. A listing must hold the archive.
archive_folder_go :: proc(pearuser: ^Pearuser, shown: ^listing.Listing, file, folder: string) -> (problem: string, ok: bool) {
    contents, is_directory, problem_found, found := archive_entry_find(pearuser, file, folder)
    if !found {
        return problem_found, false
    }
    if !is_directory {
        return fmt.tprintf("not a folder: %s", folder), false
    }
    listing.archive_enter(shown, file, hz.items_clone(contents.items), folder)
    return "", true
}

// The contents a listing tab holds for the archive at file, and whether path is a folder in it.
@(private = "file")
archive_entry_find :: proc(pearuser: ^Pearuser, file, path: string) -> (contents: listing.Archive_Contents, is_directory: bool, problem: string, ok: bool) {
    for &tab in pearuser.tabs {
        shown := (&tab.body.(listing.Listing)) or_continue
        held := shown.archive.? or_continue
        if held.file != file {
            continue
        }
        found: bool
        if is_directory, found = listing.archive_find(held, path); !found {
            return held, false, fmt.tprintf("no %s in %s", archive.inner_path(file, path), filepath.base(file)), false
        }
        return held, is_directory, "", true
    }
    return contents, false, fmt.tprintf("open %s in a listing first", filepath.base(file)), false
}

// Opens each extracted file, and says how far the others are; each frame. A failed one's folder
// goes at once.
extractions_take :: proc(pearuser: ^Pearuser) {
    finished := false
    defer if finished {
        extracted_release(pearuser)
    }
    for extraction in host.slots_used(&pearuser.extractions) {
        inner := ui.path_string(&extraction.inner)
        if !archive.extraction_done(extraction) {
            if percent := archive.extraction_percent(extraction); percent != extraction.percent_said {
                extraction.percent_said = percent
                host.say(pearuser, fmt.tprintf("extracting %s… %d%%", filepath.base(inner), percent))
            }
            continue
        }
        defer {
            archive.extraction_free(extraction)
            host.slot_give(&pearuser.extractions, extraction)
        }
        append(&pearuser.extracted, strings.clone(ui.path_string(&extraction.folder)))
        finished = true
        if password_wanted(extraction.problem) && !host.popup_up(pearuser) {
            file := ui.path_string(&extraction.archive)
            path := filepath.join({file, inner}, context.temp_allocator) or_else ""
            password_ask(pearuser, file, extraction.problem, Extraction_Retry{ui.path_of(path)})
            continue
        }
        if extraction.problem != .None {
            host.say(pearuser, fmt.tprintf("cannot extract %s: %s", inner, extraction.message))
            continue
        }
        host.message_clear(pearuser)
        tab_open(pearuser, archive.extraction_path(extraction))
    }
}

// Each extraction's folder that no tab, the workspace terminal included, is in any more is removed.
extracted_release :: proc(pearuser: ^Pearuser) {
    #reverse for folder, index in pearuser.extracted {
        if !extracted_in_use(pearuser, folder) {
            os.remove_all(folder)
            delete(folder)
            unordered_remove(&pearuser.extracted, index)
        }
    }
}

@(private = "file")
extracted_in_use :: proc(pearuser: ^Pearuser, folder: string) -> bool {
    inside :: proc(path, folder: string) -> bool {
        return path == folder || strings.has_prefix(path, folder) && strings.has_prefix(path[len(folder):], "/")
    }
    if cwd, known := terminal.folder(&pearuser.workspace_terminal); known && inside(cwd, folder) {
        return true
    }
    for &tab in pearuser.tabs {
        if shown, known := tab_folder(&tab); known && inside(shown, folder) {
            return true
        }
    }
    return false
}

// One extraction's percent, while any runs.
extraction_percent_shown :: proc(pearuser: ^Pearuser) -> (percent: u8, running: bool) {
    used := host.slots_used(&pearuser.extractions)
    if len(used) == 0 {
        return
    }
    return archive.extraction_percent(used[len(used) - 1]), true
}

// The password given for the archive, which is forgotten once it proves wrong.
password_held :: proc(pearuser: ^Pearuser, archive_path: string) -> Maybe(string) {
    if password, held := pearuser.passwords[archive_path]; held {
        return password
    }
    return nil
}

// Each held password, by archive, for a step's thread.
// (hole passwords-fixed) the map cloned for each copy or extract run; a fixed table copies by value.
passwords_clone :: proc(pearuser: ^Pearuser) -> map[string]string {
    passwords := make(map[string]string, len(pearuser.passwords))
    for archive_path, password in pearuser.passwords {
        passwords[strings.clone(archive_path)] = strings.clone(password)
    }
    return passwords
}

password_keep :: proc(pearuser: ^Pearuser, archive_path, password: string) {
    password_forget(pearuser, archive_path)
    pearuser.passwords[strings.clone(archive_path)] = strings.clone(password)
}

password_forget :: proc(pearuser: ^Pearuser, archive_path: string) {
    key, password := delete_key(&pearuser.passwords, archive_path)
    delete(key)
    ui.secret_copy_delete(password)
}

password_wanted :: proc(problem: hz.Error) -> bool {
    return problem == .Password || problem == .Wrong_Password
}

password_ask :: proc(pearuser: ^Pearuser, archive_path: string, problem: hz.Error, retry: Retry) {
    password_forget(pearuser, archive_path)
    pearuser.question = Password_Question{archive = ui.path_of(archive_path), wrong = problem == .Wrong_Password, retry = retry}
}

// A new folder under the temp folder. Temp-allocated.
@(private = "file")
extraction_folder_make :: proc(pearuser: ^Pearuser) -> (folder: string, problem: os.Error) {
    temp, made := &pearuser.temp_folder.?
    if !made {
        return "", .Not_Exist
    }
    return os.make_directory_temp(ui.path_string(&temp.path), "*", context.temp_allocator)
}
