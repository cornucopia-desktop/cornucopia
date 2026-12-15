package pome

import mu "../../vendor/microui"
import ui "libs:libsc2ui/src"
import "pear:host"
import "pear:text"

// ctrl+f's popup over the text, on the right of area; its query is kept for the next find.
find_popup_draw :: proc(pome: ^Pome, area: mu.Rect) {
    if pome.find == nil || !host.find_draw(pome, &pome.shown, area) {
        return
    }
    ui.fixed_set(&pome.find_query, host.find_query(pome))
    text.find_clear(&pome.shown)
    host.find_free(pome)
}
