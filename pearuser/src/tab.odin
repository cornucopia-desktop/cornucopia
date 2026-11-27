package pearuser

import "archive"
import "conf"
import "grammar"
import "image"
import "listing"
import "terminal"
import "text"

// Which view a file opens in, by extension. The grammar tab is opened by key, not by a file.
View_Kind :: enum {
    Listing,
    Archive,
    Text,
    Conf,
    Image,
    Terminal,
}

Tab :: struct {
    locked: bool,  // an unlocked listing or terminal follows the workspace
    body:   union {
        listing.Listing,
        archive.Archive,
        text.Text,
        conf.Conf,
        image.Image,
        terminal.Terminal,
        grammar.Grammar,
    },
}

// (hole view-by-extension :tags pearuser :sev gap :needs (config-forms)) every file opens as text; the view rules are not looked at.
view_for_path :: proc(configuration: ^Configuration, path: string) -> View_Kind {
    return .Text
}

// (hole tab-open :tags pearuser :sev gap :needs (view-by-extension)) no tab is made; the shown tab stays.
tab_open :: proc(pearuser: ^Pearuser, path: string) -> (index: int) {
    return pearuser.shown
}
