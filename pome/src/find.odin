package pome

import mu "../../vendor/microui"
import ui "libs:libsc2ui/src"
import "pear:host"
import "pear:text"

// ctrl+f's popup over the area's text, on the right of area; its query is kept for the next find.
// It ends when another text is shown.
find_popup_draw :: proc(pome: ^Pome, area: mu.Rect) {
    if pome.find == nil {
        return
    }
    shown, has_text := area_text(pome)
    if has_text && pome.find.owner == shown.id && !host.find_draw(pome, shown, area) {
        return
    }
    ui.fixed_set(&pome.find_query, host.find_query(pome))
    for &document in pome.documents[:pome.document_count] {
        if document.id == pome.find.owner {
            text.find_clear(&document)
        }
    }
    if pome.files.listing.id == pome.find.owner {
        text.find_clear(&pome.files.listing)
    }
    host.find_free(pome)
}
