// A listing goes into an archive once it is read. A file opened inside one is extracted first,
// each into a folder of its own under one temp folder, then opened from there.
package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "archive"
import "hz"
import "listing"

// A read for a tab's listing, which must still show from when it lands.
Archive_Read :: struct {
    read: ^archive.Read,
    tab:  Tab_Index,
    from: string,
}

// The tab's listing goes into the archive at path, once it is read.
archive_open :: proc(pearuser: ^Pearuser, tab: Tab_Index, shown: ^listing.Listing, path: string) {
    say(pearuser, fmt.tprintf("reading %s…", filepath.base(path)))
    append(&pearuser.archive_reads, Archive_Read{archive.read_start(path), tab, strings.clone(shown.directory)})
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
        if pending.read.problem != .None {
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

// path is a file inside the archive at archive_path.
// (hole archive-size-warning :tags pearuser :sev gap) a big file is extracted with no popup to warn first (decision 29, past 500MB).
extraction_start :: proc(pearuser: ^Pearuser, archive_path, path: string) {
    folder, problem := extraction_folder_make(pearuser)
    if problem != nil {
        say(pearuser, fmt.tprintf("cannot make a folder to extract into: %s", os.error_string(problem)))
        return
    }
    say(pearuser, fmt.tprintf("extracting %s…", filepath.base(path)))
    append(&pearuser.extractions, archive.extraction_start(archive_path, path, folder))
}

// Opens each extracted file; each frame.
extractions_take :: proc(pearuser: ^Pearuser) {
    #reverse for extraction, index in pearuser.extractions {
        if !archive.extraction_done(extraction) {
            continue
        }
        ordered_remove(&pearuser.extractions, index)
        defer archive.extraction_free(extraction)
        if extraction.problem != .None {
            say(pearuser, fmt.tprintf("cannot extract %s: %s", extraction.inner, extraction.message))
            continue
        }
        status_clear(pearuser)
        tab_open(pearuser, archive.extraction_path(extraction))
    }
}

// A new folder under the temp folder, which is made first if it is not yet. Temp-allocated.
@(private = "file")
extraction_folder_make :: proc(pearuser: ^Pearuser) -> (folder: string, problem: os.Error) {
    if _, made := pearuser.extract_folder.?; !made {
        pearuser.extract_folder = os.make_directory_temp("", "pearuser-*", context.allocator) or_return
    }
    return os.make_directory_temp(pearuser.extract_folder.?, "*", context.temp_allocator)
}
