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
    text.serve(shown, host.language_servers, document_workspace(host.settings.workspace, path))
    return true
}

// Writes its file, or asks first when the file changed on disk. What to say, or the problem.
text_save :: proc(host: ^Host, shown: ^text.Text) -> (said: string, ok: bool) {
    if text.changed_on_disk(shown) {
        host.save_asked = shown
        return fmt.tprintf("%s changed on disk", ui.path_string(&shown.path)), false
    }
    return text_write(host, shown)
}

// Writes its file; the user's Lua is loaded again when it is that. What to say, or the problem.
text_write :: proc(host: ^Host, shown: ^text.Text) -> (said: string, ok: bool) {
    said = text.save(shown) or_return
    if ui.path_string(&shown.path) != user_lua_path(host) {
        return said, true
    }
    told := make([dynamic]string, context.temp_allocator)
    append(&told, said)
    append(&told, ..user_lua_load(host))
    return strings.join(told[:], "; ", context.temp_allocator), true
}
