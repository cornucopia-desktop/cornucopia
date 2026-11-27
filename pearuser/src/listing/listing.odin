// A folder's entries, and the file operations copied from oter.
package listing

import ui "../../../libsc2ui/src"

Listing :: struct {
    directory: string,
    entries:   [dynamic]string,
}

// (hole listing-from-oter :tags pearuser :sev gap) a folder shows nothing; oter's pane and file operations are not brought over.
draw :: proc(app: ^ui.App, listing: ^Listing) {
}
