// Unsaved documents kept in their workspaces' rings (pear:unsaved), at most once a second while
// edits come and again at quit. A document opened takes its edits back from its ring; FILE's
// workspace's ring reopens whole as pome starts.
package pome

import "core:hash"
import "core:os"
import "core:time"
import ui "libs:libsc2ui/src"
import "pear:helix"
import "pear:host"
import "pear:text"
import "pear:unsaved"

UNSAVED_AFTER :: time.Second

// A document as last looked at; another is an edit, an undo or a save.
Unsaved_Seen :: struct {
    revision: u64,
    modified: bool,
}

// A document's text in its ring.
Unsaved_Kept :: struct {
    hash:     u64,  // 0 for none
    revision: u64,  // the document's when last kept
}

// The rings written once unsaved_follow's timer comes due.
unsaved_take :: proc(pome: ^Pome) {
    if ui.timer_take(&pome.unsaved_timer) {
        pome.unsaved_due_set = false
        unsaved_write(pome)
    }
}

// A document edited since it was last looked at sets the timer, unless it is set.
unsaved_follow :: proc(pome: ^Pome) {
    for &document, index in pome.documents[:pome.document_count] {
        now := Unsaved_Seen{helix.revision(document.document), text.modified(&document)}
        if now == pome.unsaved_seen[index] {
            continue
        }
        pome.unsaved_seen[index] = now
        if !pome.unsaved_due_set {
            ui.timer_set(&pome.unsaved_timer, UNSAVED_AFTER)
            pome.unsaved_due_set = true
        }
    }
}

// Each modified document's text into its ring, unless kept as it is; each saved one out.
unsaved_write :: proc(pome: ^Pome) {
    for &document, index in pome.documents[:pome.document_count] {
        kept := &pome.unsaved_kept[index]
        revision, modified := helix.revision(document.document), text.modified(&document)
        if kept.hash == 0 ? !modified : modified && kept.revision == revision {
            continue
        }
        path := ui.path_string(&document.path)
        folder := unsaved_folder(pome, path) or_continue
        if !modified {
            unsaved.drop(folder, path)
            kept^ = {}
            continue
        }
        contents := text.contents(&document)
        hash := contents_hash(contents)
        if hash != kept.hash {
            if problem := unsaved.write(folder, {path, document.written, contents}); problem != nil {
                host.say(pome, "unsaved edits could not be kept")
                continue
            }
        }
        kept^ = {hash, revision}
    }
}

// The document's edits back from its ring, as unsaved edits over its file; held is its entry when
// it was read already.
unsaved_apply :: proc(pome: ^Pome, index: int, held: Maybe(unsaved.Entry)) {
    document := &pome.documents[index]
    entry, has_entry := held.?
    if !has_entry {
        path := ui.path_string(&document.path)
        if folder, found := unsaved_folder(pome, path); found {
            entry, has_entry = unsaved.find(folder, path)
        }
    }
    if !has_entry {
        return
    }
    text.replace_diffed(document, entry.contents)
    document.written = entry.written
    pome.unsaved_kept[index] = {contents_hash(entry.contents), helix.revision(document.document)}
}

// Each document in path's workspace's ring opened, then path shown, with no places to go back to.
unsaved_reopen :: proc(pome: ^Pome, path: string) -> (problem: string, ok: bool) {
    workspace := os.is_dir(path) ? host.folder_workspace(pome.settings.workspace, path) : host.document_workspace(pome.settings.workspace, path)
    if folder, found := unsaved.folder("pome", workspace); found {
        for entry in unsaved.read(folder) {
            document_open(pome, entry.path, entry)
        }
    }
    problem, ok = document_open(pome, path)
    pome.back.count, pome.forward.count = 0, 0
    return
}

@(private = "file")
unsaved_folder :: proc(pome: ^Pome, path: string) -> (string, bool) {
    return unsaved.folder("pome", host.document_workspace(pome.settings.workspace, path))
}

// Never 0, which is none kept.
@(private = "file")
contents_hash :: proc(contents: string) -> u64 {
    return hash.fnv64a(transmute([]u8)contents) | 1
}
