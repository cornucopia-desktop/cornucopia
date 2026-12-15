// A text as both apps open and save it.
package host

import "core:fmt"
import "core:os"
import "core:strings"
import ui "libs:libsc2ui/src"
import "../text"

// path into shown, with the settings, colors and servers every text has. A problem goes to the
// status line.
text_open :: proc(host: ^Host, shown: ^text.Text, path: string) -> bool {
    if problem := text.open(shown, path); problem != nil {
        say(host, fmt.tprintf("cannot open %s: %s", path, os.error_string(problem)))
        return false
    }
    host.texts_opened += 1
    shown.id = host.texts_opened
    shown.caret_centered = host.settings.caret_centered
    shown.completing = host.settings.completion
    shown.hovering = host.settings.hover
    highlight_start(host, shown)
    text.serve(shown, host.language_servers)
    return true
}

// Writes its file; the user's Lua is loaded again when it is that. What to say, or the problem.
text_save :: proc(host: ^Host, shown: ^text.Text) -> (said: string, ok: bool) {
    // (hole save-over-changed :tags (pearuser pome editor) :sev gap) a save writes over the file whatever changed on disk since it was opened; another window's or git's edits go without a word.
    said = text.save(shown) or_return
    if ui.path_string(&shown.path) != user_lua_path(host) {
        return said, true
    }
    told := make([dynamic]string, context.temp_allocator)
    append(&told, said)
    append(&told, ..user_lua_load(host))
    return strings.join(told[:], "; ", context.temp_allocator), true
}
