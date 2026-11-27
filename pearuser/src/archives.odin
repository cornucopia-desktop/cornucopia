// A listing goes into an archive once it is read. A file opened inside one is extracted first,
// each into a folder of its own under one temp folder, then opened from there. A password, once
// given, is kept for the archive while pearuser runs.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "archive"
import "hz"
import "listing"

EXTRACTION_WARNING :: 500 * 1000 * 1000  // bytes; past it a popup asks first

// A read for a tab's listing, which must still show from when it lands.
Archive_Read :: struct {
    read: ^archive.Read,
    tab:  Tab_Index,
    from: string,
}

// The tab's listing, at from, goes into the archive at path once it is read.
archive_open :: proc(pearuser: ^Pearuser, tab: Tab_Index, from, path: string) {
    say(pearuser, fmt.tprintf("reading %s…", filepath.base(path)))
    append(&pearuser.archive_reads, Archive_Read{archive.read_start(path, password_held(pearuser, path)), tab, strings.clone(from)})
}

// Lands each read; each frame.
archive_reads_take :: proc(pearuser: ^Pearuser) {
    #reverse for pending, index in pearuser.archive_reads {
        if !archive.read_done(pending.read) {
            continue
        }
        ordered_remove(&pearuser.archive_reads, index)
        defer {
            archive.read_free(pending.read)
            delete(pending.from)
        }
        problem := pending.read.problem
        if password_wanted(problem) && pearuser.question == nil {
            password_ask(pearuser, pending.read.path, problem, Read_Retry{pending.tab, strings.clone(pending.from)})
            continue
        }
        if problem != .None {
            say(pearuser, archive.refusal(pending.read))
            continue
        }
        status_clear(pearuser)
        if int(pending.tab) >= len(pearuser.tabs) {
            continue
        }
        if shown, is_listing := &pearuser.tabs[pending.tab].body.(listing.Listing); is_listing && shown.directory == pending.from {
            listing.archive_enter(shown, pending.read.path, hz.items_clone(pending.read.items))
        }
    }
}

// path is a file inside the archive; past EXTRACTION_WARNING bytes, a popup asks first.
extraction_ask :: proc(pearuser: ^Pearuser, contents: listing.Archive_Contents, path: string) {
    inner := archive.inner_path(contents.file, path)
    for item in contents.items {
        if item.path == inner && item.size > EXTRACTION_WARNING {
            if pearuser.question != nil {
                say(pearuser, "answer the popup first")
                return
            }
            pearuser.question = Size_Question{strings.clone(contents.file), strings.clone(path), item.size}
            return
        }
    }
    extraction_start(pearuser, contents.file, path)
}

// path is a file inside the archive at archive_path.
extraction_start :: proc(pearuser: ^Pearuser, archive_path, path: string) {
    folder, problem := extraction_folder_make(pearuser)
    if problem != nil {
        say(pearuser, fmt.tprintf("cannot make a folder to extract into: %s", os.error_string(problem)))
        return
    }
    say(pearuser, fmt.tprintf("extracting %s…", filepath.base(path)))
    append(&pearuser.extractions, archive.extraction_start(archive_path, path, folder, password_held(pearuser, archive_path)))
}

// Opens each extracted file; each frame.
extractions_take :: proc(pearuser: ^Pearuser) {
    #reverse for extraction, index in pearuser.extractions {
        if !archive.extraction_done(extraction) {
            continue
        }
        ordered_remove(&pearuser.extractions, index)
        defer archive.extraction_free(extraction)
        if password_wanted(extraction.problem) && pearuser.question == nil {
            path := filepath.join({extraction.archive, extraction.inner}) or_else ""
            password_ask(pearuser, extraction.archive, extraction.problem, Extraction_Retry{path})
            continue
        }
        if extraction.problem != .None {
            say(pearuser, fmt.tprintf("cannot extract %s: %s", extraction.inner, extraction.message))
            continue
        }
        status_clear(pearuser)
        tab_open(pearuser, archive.extraction_path(extraction))
    }
}

// The password given for the archive, which is forgotten once it proves wrong.
password_held :: proc(pearuser: ^Pearuser, archive_path: string) -> Maybe(string) {
    if password, held := pearuser.passwords[archive_path]; held {
        return password
    }
    return nil
}

password_keep :: proc(pearuser: ^Pearuser, archive_path, password: string) {
    password_forget(pearuser, archive_path)
    pearuser.passwords[strings.clone(archive_path)] = strings.clone(password)
}

password_forget :: proc(pearuser: ^Pearuser, archive_path: string) {
    key, password := delete_key(&pearuser.passwords, archive_path)
    delete(key)
    delete(password)
}

@(private = "file")
password_wanted :: proc(problem: hz.Error) -> bool {
    return problem == .Password || problem == .Wrong_Password
}

@(private = "file")
password_ask :: proc(pearuser: ^Pearuser, archive_path: string, problem: hz.Error, retry: Retry) {
    password_forget(pearuser, archive_path)
    pearuser.question = Password_Question{archive = strings.clone(archive_path), wrong = problem == .Wrong_Password, retry = retry}
}

// A new folder under the temp folder, which is made first if it is not yet. Temp-allocated.
@(private = "file")
extraction_folder_make :: proc(pearuser: ^Pearuser) -> (folder: string, problem: os.Error) {
    if _, made := pearuser.extract_folder.?; !made {
        pearuser.extract_folder = os.make_directory_temp("", "pearuser-*", context.allocator) or_return
    }
    return os.make_directory_temp(pearuser.extract_folder.?, "*", context.temp_allocator)
}
