// fff's index, made at the first pick and moved to the folder each pick is from. Past (pick
// :warning), a guess from a count of the folder, a popup asks first: tools/fff_memory measured the
// weights, at FINDER_FFF_COMMIT.
package pearuser

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import ui "figlibs:libsc2ui/src"
import "fff"

FINDER_FFF_COMMIT :: "95fd777c2529fc7b4d7572dabff64cc07268f2c5"
FINDER_WEIGHTS :: fff.Weights {
    base          = 5694013,
    per_file      = 124.2,
    per_folder    = 174.8,
    per_path_byte = 1.25,
}

Finder :: struct {
    index:  fff.Finder,
    folder: string,
}

// Whether folder is indexed, or would take no more than (pick :warning) to index.
finder_within_warning :: proc(pearuser: ^Pearuser, folder: string) -> bool {
    if held, made := pearuser.finder.?; made && held.folder == folder {
        return true
    }
    _, within := fff.count(folder, FINDER_WEIGHTS, f64(pearuser.configuration.pick_warning) * 1e6)
    return within
}

// The index of folder, made or moved there. A problem goes to the status line.
finder_place :: proc(pearuser: ^Pearuser, folder: string) -> (finder: ^Finder, ok: bool) {
    if held, made := &pearuser.finder.?; made && held.folder == folder {
        return held, true
    }
    if held, made := &pearuser.finder.?; made {
        if problem, moved := fff.move(held.index, folder); !moved {
            say(pearuser, fmt.tprintf("fff cannot index %s: %s", folder, problem))
            return
        }
        delete(held.folder)
        held.folder = strings.clone(folder)
        return held, true
    }
    frecency := filepath.join({ui.data_home(), "pearuser", "frecency"}, context.temp_allocator) or_else ""
    index, problem, opened := fff.open(folder, frecency)
    if !opened {
        say(pearuser, fmt.tprintf("fff cannot index %s: %s", folder, problem))
        return
    }
    pearuser.finder = Finder{index, strings.clone(folder)}
    return &pearuser.finder.?, true
}

finder_close :: proc(pearuser: ^Pearuser) {
    if finder, made := pearuser.finder.?; made {
        fff.close(finder.index)
        delete(finder.folder)
        pearuser.finder = nil
    }
}
