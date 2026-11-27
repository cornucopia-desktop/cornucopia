// A listing inside an archive, through hatchzip.
package archive

import ui "../../../libsc2ui/src"
import "../listing"

Archive :: struct {
    using contents: listing.Listing,
    archive_path:   string,
}

// (hole archive-hatchzip :tags pearuser :sev gap :needs (listing-from-oter)) an archive shows nothing; oter's hz is not brought over.
draw :: proc(app: ^ui.App, archive: ^Archive) {
}
