// fff's index, made at the first pick and moved to the folder each pick is from. Past (pick
// :warning), a guess from a count of the folder, a popup asks first: tools/fff_memory measured the
// weights, at FINDER_FFF_COMMIT.
package host

import "core:fmt"
import ui "libs:libsc2ui/src"
import "../fff"

FINDER_FFF_COMMIT :: "95fd777c2529fc7b4d7572dabff64cc07268f2c5"
FINDER_WEIGHTS :: fff.Weights {
    base          = 5694013,
    per_file      = 124.2,
    per_folder    = 174.8,
    per_path_byte = 1.25,
}

Finder :: struct {
    index:  fff.Finder,
    folder: ui.Path,
}

// Whether folder is indexed, or would take no more than (pick :warning) to index.
finder_within_warning :: proc(host: ^Host, folder: string) -> bool {
    if held, made := &host.finder.?; made && ui.path_string(&held.folder) == folder {
        return true
    }
    _, within := fff.count(folder, FINDER_WEIGHTS, f64(host.settings.pick_warning) * 1e6)
    return within
}

// The index of folder, made or moved there. A problem goes to the status line.
finder_place :: proc(host: ^Host, folder: string) -> (finder: ^Finder, ok: bool) {
    if held, made := &host.finder.?; made && ui.path_string(&held.folder) == folder {
        return held, true
    }
    if held, made := &host.finder.?; made {
        if problem, moved := fff.move(held.index, folder); !moved {
            say(host, fmt.tprintf("fff cannot index %s: %s", folder, problem))
            return
        }
        ui.path_set(&held.folder, folder)
        return held, true
    }
    frecency := ui.path_expand(fmt.tprintf("~/.local/share/%s/frecency", host.name))
    index, problem, opened := fff.open(folder, frecency)
    if !opened {
        say(host, fmt.tprintf("fff cannot index %s: %s", folder, problem))
        return
    }
    host.finder = Finder{index, ui.path_of(folder)}
    return &host.finder.?, true
}

finder_close :: proc(host: ^Host) {
    if finder, made := host.finder.?; made {
        fff.close(finder.index)
        host.finder = nil
    }
}
