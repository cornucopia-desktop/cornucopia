// The open documents, one per file, and the places back and forward go to.
package pome

import "core:fmt"
import "core:os"
import "core:path/filepath"
import ui "libs:libsc2ui/src"
import "pear:host"
import "pear:text"
import "pear:unsaved"

// (hole pome-documents-cap :tags pome :sev gap) DOCUMENTS_MAX is fixed at 64 with no close op or eviction; opening a 65th file in a session fails until restart.
DOCUMENTS_MAX :: 64
PLACES_MAX :: 64  // past it, the oldest is dropped

Place :: struct {
    document: int,
    caret:    text.Position,
    top_line: int,
}

Places :: struct {
    places: [PLACES_MAX]Place,
    count:  int,
}

document_shown :: proc(pome: ^Pome) -> ^text.Text {
    return &pome.documents[pome.shown]
}

// Shows path's document in the editor, opening it unless it is open; where it was is kept for
// back. A folder shows in files instead. held is its ring's entry when it was read already.
document_open :: proc(pome: ^Pome, given: string, held: Maybe(unsaved.Entry) = nil) -> (problem: string, ok: bool) {
    path := filepath.clean(given, context.temp_allocator) or_else given
    if os.is_dir(path) {
        if problem = files_go(pome, path); problem != "" {
            return problem, false
        }
        pome.view = .Files
        return "", true
    }
    for &document, index in pome.documents[:pome.document_count] {
        if ui.path_string(&document.path) == path {
            remember(pome)
            pome.shown = index
            pome.view = .Editor
            return "", true
        }
    }
    if pome.document_count == DOCUMENTS_MAX {
        return fmt.tprintf("pome holds %d documents at most", DOCUMENTS_MAX), false
    }
    if !host.text_open(pome, &pome.documents[pome.document_count], path) {
        return host.message_text(pome), false
    }
    pome.unsaved_kept[pome.document_count] = {}
    unsaved_apply(pome, pome.document_count, held)
    if pome.document_count > 0 {
        remember(pome)
    }
    pome.shown = pome.document_count
    pome.document_count += 1
    pome.view = .Editor
    return "", true
}

// Back goes where the shown document was, forward where back left; false when there is none.
history_step :: proc(pome: ^Pome, from, to: ^Places) -> bool {
    if from.count == 0 {
        return false
    }
    from.count -= 1
    place := from.places[from.count]
    places_push(to, place_here(pome))
    place_show(pome, place)
    return true
}

// Where the shown document is, for back; forward starts over.
@(private = "file")
remember :: proc(pome: ^Pome) {
    places_push(&pome.back, place_here(pome))
    pome.forward.count = 0
}

@(private = "file")
place_here :: proc(pome: ^Pome) -> Place {
    shown := document_shown(pome)
    return {pome.shown, text.caret(shown), shown.top_line}
}

@(private = "file")
place_show :: proc(pome: ^Pome, place: Place) {
    pome.shown = place.document
    shown := document_shown(pome)
    text.go_to(shown, place.caret)
    shown.top_line = place.top_line
}

@(private = "file")
places_push :: proc(places: ^Places, place: Place) {
    if places.count == PLACES_MAX {
        copy(places.places[:], places.places[1:])
        places.count -= 1
    }
    places.places[places.count] = place
    places.count += 1
}
