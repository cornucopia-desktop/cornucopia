// Unsaved documents kept in their workspaces' rings (pear:unsaved), at most once a second while
// edits come and again at quit. A document opened takes its edits back from its ring; FILE's
// workspace's ring reopens whole as pome starts.
package pome

import "core:hash"
import "core:os"
import "core:time"
import ui "libs:libsc2ui/src"
import "pear:host"
import "pear:text"
import "pear:unsaved"

UNSAVED_AFTER :: time.Second

// (hole pome-unsaved-dirty-check :tags pome :sev polish) unsaved_take arms its 1s timer on any keypress or mouse click and serializes and hashes every modified document's full text; it should only run when a document was actually edited.
// The ring written a second after the first input since it was last written.
unsaved_take :: proc(pome: ^Pome) {
    if !pome.unsaved_due_set && (ui.non_modifier_key_pressed(pome) || pome.ctx.mouse_pressed_bits != {}) {
        ui.timer_set(&pome.unsaved_timer, UNSAVED_AFTER)
        pome.unsaved_due_set = true
    }
    if ui.timer_take(&pome.unsaved_timer) {
        pome.unsaved_due_set = false
        unsaved_write(pome)
    }
}

// Each modified document's text into its ring, unless kept as it is; each saved one out.
unsaved_write :: proc(pome: ^Pome) {
    for &document, index in pome.documents[:pome.document_count] {
        path := ui.path_string(&document.path)
        folder := unsaved_folder(pome, path) or_continue
        kept := &pome.unsaved_kept[index]
        if !text.modified(&document) {
            if kept^ != 0 {
                unsaved.drop(folder, path)
                kept^ = 0
            }
            continue
        }
        contents := text.contents(&document)
        if contents_hash(contents) == kept^ {
            continue
        }
        if problem := unsaved.write(folder, {path, document.written, contents}); problem != nil {
            host.say(pome, "unsaved edits could not be kept")
            continue
        }
        kept^ = contents_hash(contents)
    }
}

// The document's edits back from its ring, as unsaved edits over its file.
unsaved_apply :: proc(pome: ^Pome, index: int) {
    document := &pome.documents[index]
    path := ui.path_string(&document.path)
    folder, found := unsaved_folder(pome, path)
    if !found {
        return
    }
    entry, has_entry := unsaved.find(folder, path)
    if !has_entry {
        return
    }
    text.replace_diffed(document, entry.contents)
    document.written = entry.written
    pome.unsaved_kept[index] = contents_hash(entry.contents)
}

// Each document in path's workspace's ring opened, then path shown, with no places to go back to.
unsaved_reopen :: proc(pome: ^Pome, path: string) -> (problem: string, ok: bool) {
    workspace := os.is_dir(path) ? host.folder_workspace(pome.settings.workspace, path) : host.document_workspace(pome.settings.workspace, path)
    if folder, found := unsaved.folder("pome", workspace); found {
        for entry in unsaved.read(folder) {
            document_open(pome, entry.path)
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
