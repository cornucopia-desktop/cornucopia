// A text as both apps open and save it.
package host

import "core:fmt"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import "../text"

// path into shown, with the settings, colors and servers every text has. A problem goes to the
// status line.
text_open :: proc(host: ^Host, shown: ^text.Text, path: string) -> bool {
    if problem := text.open(shown, path); problem != "" {
        say(host, problem)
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

Reload_Question :: struct {
    shown:     ^text.Text,
    differing: int,  // lines, as asked
}

DISK_CHECK_EVERY :: time.Second

// The text whose file was looked at last, by its path, and when.
Disk_Checked :: struct {
    path: ui.Path,
    at:   time.Tick,
}

// The shown text read again when its file changed on disk: at once while unmodified, else asked.
// Its file is looked at as it comes to show and after a run, else at most once each
// DISK_CHECK_EVERY.
text_disk_check :: proc(host: ^Host) {
    if host.reload_asked != nil || host.save_asked != nil {
        return
    }
    shown, has_text := host.hooks.text_at(host, host.hooks.shown(host))
    if !has_text {
        return
    }
    checked, path := &host.disk_checked, ui.path_string(&shown.path)
    if time.tick_since(checked.at) < DISK_CHECK_EVERY && ui.path_string(&checked.path) == path {
        return
    }
    checked.at = time.tick_now()
    ui.path_set(&checked.path, path)
    if !text.changed_on_disk(shown) {
        return
    }
    if text.modified(shown) {
        host.reload_asked = Reload_Question{shown, text.lines_differing(shown)}
    } else if problem := text.reload(shown); problem != "" {
        say(host, problem)
    }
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
