package pearuser

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import ui "libs:libsc2ui/src"
import mu "../../vendor/microui"
import "conf"
import "grammar"
import "image"
import "listing"
import "terminal"
import "text"
import "host"

// Which view a file opens in, by extension. The grammar tab is opened by key, not by a file. A
// listing renaming is the rename view.
View_Kind :: enum {
    Listing,
    Archive,
    Rename,
    Text,
    Conf,
    Image,
    Terminal,
}

// A tab's ring in the tab row, in the row's order.
Tab_Kind :: enum {
    Files,
    Editor,
    Terminal,
    Grammar,
    Overlay,
}

KIND_NAMES := [Tab_Kind]string {
    .Files    = "files",
    .Editor   = "editor",
    .Terminal = "terminal",
    .Grammar  = "grammar",
    .Overlay  = "overlay",
}

// base16 slots, never 0A (unsaved) or 08 (problems).
KIND_COLORS := [Tab_Kind]int {
    .Files    = 0xD,
    .Editor   = 0xB,
    .Terminal = 0xE,
    .Grammar  = 0xC,
    .Overlay  = 0xF,
}

Tab :: struct {
    number:     Tab_Number,
    locked:     bool,  // an unlocked listing or terminal follows the workspace
    body:       Tab_Body,
    shown_last: time.Tick,  // the last frame it was the shown tab
    // (hole query-fixed) find_query cloned from find.query on close; a [FIND_QUERY_BYTES]u8 and a length.
    find_query: string,  // its last find's
}

Tab_Body :: union #no_nil {
    listing.Listing,
    text.Text,
    Lua_Overlay,
    conf.Conf,
    image.Image,
    terminal.Terminal,
    grammar.Grammar,
}

// A folder is a listing; a file's view comes from the first view rule with its extension, else text.
view_for_path :: proc(configuration: ^Configuration, path: string) -> View_Kind {
    if os.is_dir(path) {
        return .Listing
    }
    extension := strings.to_lower(strings.trim_prefix(filepath.ext(path), "."), context.temp_allocator)
    for rule in configuration.views {
        for named in rule.extensions {
            if named == extension {
                return rule.kind
            }
        }
    }
    return .Text
}

// Shows the tab that has the file open already, else the files tab shown last goes to a folder or
// an archive, else tab_make.
tab_open :: proc(pearuser: ^Pearuser, given: string) {
    path, _ := filepath.clean(host.path_resolve(given, ui.path_string(&pearuser.workspace)), context.temp_allocator)
    if index, open := file_tab(pearuser, path); open {
        pearuser.shown = index
        return
    }
    view := view_for_path(&pearuser.configuration, path)
    index, has_files := tab_latest(pearuser, {.Files})
    if !has_files || view not_in LISTING_VIEWS {
        tab_make(pearuser, path, view)
        return
    }
    shown := &pearuser.tabs[index].body.(listing.Listing)
    pearuser.shown = index
    if view == .Listing {
        listing.go(shown, path)
        return
    }
    listing.go_at(shown, filepath.dir(path), filepath.base(path))
    archive_open(pearuser, pearuser.tabs[index].number, ui.path_string(&shown.directory), path)
}

// Shows the tab that has the file open already, else tab_make: a folder gets a tab of its own.
tab_open_new :: proc(pearuser: ^Pearuser, given: string) {
    path, _ := filepath.clean(host.path_resolve(given, ui.path_string(&pearuser.workspace)), context.temp_allocator)
    if index, open := file_tab(pearuser, path); open {
        pearuser.shown = index
        return
    }
    tab_make(pearuser, path, view_for_path(&pearuser.configuration, path))
}

// Makes the tab and shows it. New tabs start locked or not as config says.
@(private = "file")
tab_make :: proc(pearuser: ^Pearuser, path: string, view: View_Kind) {
    #partial switch view {
    case .Listing:
        shown: listing.Listing
        listing.open(&shown, path)
        tab_add(pearuser, shown)
    case .Archive:
        shown: listing.Listing
        listing.open_at(&shown, filepath.dir(path), filepath.base(path))
        tab_add(pearuser, shown)
        archive_open(pearuser, pearuser.tabs[len(pearuser.tabs) - 1].number, ui.path_string(&shown.directory), path)
    case .Text:
        switch editor in pearuser.configuration.editor {
        case Built_In_Editor:
            text_tab_open(pearuser, path)
        case Terminal_Editor:
            editor_tab_open(pearuser, editor, path)
        }
    case .Conf:
        text_tab_open(pearuser, path)
    case .Image:
        shown: image.Image
        if !image.open(&shown, path) {
            host.say(pearuser, fmt.tprintf("cannot read %s as an image", path))
            return
        }
        tab_add(pearuser, shown)
    case:
        host.say(pearuser, fmt.tprintf("no view opens %s yet", path))
    }
}

// The text, .conf or image tab with path open; the overlay is apart from its file.
@(private = "file")
file_tab :: proc(pearuser: ^Pearuser, path: string) -> (index: Tab_Index, open: bool) {
    for &tab, candidate in pearuser.tabs {
        #partial switch &body in tab.body {
        case text.Text:
            open = ui.path_string(&body.path) == path
        case conf.Conf:
            open = body.path == path
        case image.Image:
            open = ui.path_string(&body.path) == path
        }
        if open {
            return Tab_Index(candidate), true
        }
    }
    return
}

// The text view, whatever the configured editor.
// (hole host-text-open :tags (extract pearuser pome) :sev gap :needs (host-highlight host-language-servers host-config)) a text's flags, colors and servers are set here; host_text_open(^Host, ^text.Text) for both apps, tab_add staying pearuser's.
text_tab_open :: proc(pearuser: ^Pearuser, path: string) {
    shown: text.Text
    if problem := text.open(&shown, path); problem != nil {
        host.say(pearuser, fmt.tprintf("cannot open %s: %s", path, os.error_string(problem)))
        return
    }
    // the .conf view is to come (decision 28): the text view, judged once (decision 16)
    shown.is_forms = view_for_path(&pearuser.configuration, path) == .Conf && conf.is_forms(conf.cut(path, text.contents(&shown, context.temp_allocator), context.temp_allocator)[:])
    shown.caret_centered = pearuser.configuration.caret_centered
    shown.completing = pearuser.configuration.completion
    shown.hovering = pearuser.configuration.hover
    highlight_start(pearuser, &shown)
    text.serve(&shown, pearuser.language_servers)
    tab_add(pearuser, shown)
}

// A terminal tab in the file's folder, running the editor on it.
@(private = "file")
editor_tab_open :: proc(pearuser: ^Pearuser, editor: Terminal_Editor, path: string) {
    shell: terminal.Terminal
    if refusal, refused := terminal.open_on_file(&shell, filepath.dir(path), editor.program, path).?; refused {
        host.say(pearuser, fmt.tprintf("cannot open %s in %s: %s", path, editor.program, terminal.REFUSAL_TEXTS[refusal]))
        return
    }
    tab_add(pearuser, shell)
}

// If it was shown, its kind's tab shown last is, else any tab's, else the workspace terminal.
tab_close :: proc(pearuser: ^Pearuser, index: Tab_Index) {
    kind := tab_kind(&pearuser.tabs[index])
    tab_body_close(&pearuser.tabs[index].body)
    delete(pearuser.tabs[index].find_query)
    ordered_remove(&pearuser.tabs, int(index))
    extracted_release(pearuser)
    shown, is_tab := pearuser.shown.(Tab_Index)
    switch {
    case !is_tab || shown < index:
    case shown > index:
        pearuser.shown = shown - 1
    case:
        pearuser.shown = kind_latest(pearuser, kind) or_else tab_latest_shown(pearuser)
    }
}

// Any kind's tab shown last, else the workspace terminal.
@(private = "file")
tab_latest_shown :: proc(pearuser: ^Pearuser) -> Shown {
    if index, found := tab_latest(pearuser, ~bit_set[Tab_Kind]{}); found {
        return index
    }
    return Workspace_Terminal{}
}

// The tab becomes a shell in folder.
tab_terminal :: proc(tab: ^Tab, folder: string) {
    tab_body_close(&tab.body)
    shell: terminal.Terminal
    terminal.open(&shell, folder)
    tab.body = shell
}

// The tab becomes a listing of folder.
tab_listing :: proc(tab: ^Tab, folder: string) {
    tab_body_close(&tab.body)
    shown: listing.Listing
    listing.open(&shown, folder)
    tab.body = shown
}

// A shell that has ended leaves a listing of its last folder; t0's starts again in the workspace.
shells_ended_take :: proc(pearuser: ^Pearuser) {
    if terminal.ended(&pearuser.workspace_terminal) {
        terminal.close(&pearuser.workspace_terminal)
        terminal.open(&pearuser.workspace_terminal, ui.path_string(&pearuser.workspace))
    }
    for &tab in pearuser.tabs {
        if shell, is_terminal := &tab.body.(terminal.Terminal); is_terminal && terminal.ended(shell) {
            folder, _ := terminal.folder(shell)
            tab_listing(&tab, folder)
        }
    }
}

@(private = "file")
tab_body_close :: proc(body: ^Tab_Body) {
    switch &shown in body {
    case listing.Listing:
        listing.leave(&shown)
        listing.close(&shown)
    case text.Text:
        text.close(&shown)
    case Lua_Overlay:
        text.close(&shown.text)
    case image.Image:
        image.close(&shown)
    case terminal.Terminal:
        terminal.close(&shown)
    case grammar.Grammar:
        grammar.close(&shown)
    case conf.Conf:
    }
}

// A text tab's text, the overlay's too.
tab_text :: proc(tab: ^Tab) -> (shown: ^text.Text, ok: bool) {
    #partial switch &body in tab.body {
    case text.Text:
        return &body, true
    case Lua_Overlay:
        return &body.text, true
    }
    return nil, false
}

// The tab given number, while it is open.
tab_numbered :: proc(pearuser: ^Pearuser, number: Tab_Number) -> (index: Tab_Index, open: bool) {
    for tab, candidate in pearuser.tabs {
        if tab.number == number {
            return Tab_Index(candidate), true
        }
    }
    return
}

tab_add :: proc(pearuser: ^Pearuser, body: Tab_Body) {
    pearuser.tabs_numbered += 1
    append(&pearuser.tabs, Tab{number = pearuser.tabs_numbered, locked = pearuser.configuration.locked, body = body})
    pearuser.shown = Tab_Index(len(pearuser.tabs) - 1)
}

// The grammar tab's, opened if none is.
grammar_tab_index :: proc(pearuser: ^Pearuser) -> Tab_Index {
    for &tab, index in pearuser.tabs {
        if _, is_grammar := tab.body.(grammar.Grammar); is_grammar {
            return Tab_Index(index)
        }
    }
    shown: grammar.Grammar
    grammar.open(&shown)
    tab_add(pearuser, shown)
    return Tab_Index(len(pearuser.tabs) - 1)
}

// The workspace terminal is a terminal; the grammar tab has no view.
shown_view :: proc(pearuser: ^Pearuser) -> (view: View_Kind, ok: bool) {
    switch index in pearuser.shown {
    case Workspace_Terminal:
        return .Terminal, true
    case Tab_Index:
        return tab_view(&pearuser.tabs[index])
    }
    return {}, false
}

// Each frame, after the steps that may show another tab.
tab_shown_mark :: proc(pearuser: ^Pearuser) {
    switch index in pearuser.shown {
    case Workspace_Terminal:
        pearuser.workspace_terminal_shown_last = time.tick_now()
    case Tab_Index:
        pearuser.tabs[index].shown_last = time.tick_now()
    }
}

LISTING_VIEWS :: bit_set[View_Kind]{.Listing, .Archive, .Rename}  // a listing tab's

// The tab of one of kinds shown last; of those never shown, the first.
tab_latest :: proc(pearuser: ^Pearuser, kinds: bit_set[Tab_Kind]) -> (latest: Tab_Index, found: bool) {
    for &tab, index in pearuser.tabs {
        if tab_kind(&tab) in kinds && (!found || time.tick_diff(pearuser.tabs[latest].shown_last, tab.shown_last) > 0) {
            latest, found = Tab_Index(index), true
        }
    }
    return
}

// The ring's tab shown last; the workspace terminal is the terminal ring's first.
kind_latest :: proc(pearuser: ^Pearuser, kind: Tab_Kind) -> (latest: Shown, found: bool) {
    index, has_tab := tab_latest(pearuser, {kind})
    if kind == .Terminal && (!has_tab || time.tick_diff(pearuser.tabs[index].shown_last, pearuser.workspace_terminal_shown_last) >= 0) {
        return Workspace_Terminal{}, true
    }
    return index, has_tab
}

tab_kind :: proc(tab: ^Tab) -> Tab_Kind {
    switch _ in tab.body {
    case listing.Listing:
        return .Files
    case text.Text, conf.Conf, image.Image:
        return .Editor
    case terminal.Terminal:
        return .Terminal
    case grammar.Grammar:
        return .Grammar
    case Lua_Overlay:
        return .Overlay
    }
    return .Files
}

shown_kind :: proc(pearuser: ^Pearuser) -> Tab_Kind {
    switch index in pearuser.shown {
    case Workspace_Terminal:
        return .Terminal
    case Tab_Index:
        return tab_kind(&pearuser.tabs[index])
    }
    return .Terminal
}

// Its tabs in the order they were opened, the workspace terminal first in the terminal ring.
// Temp-allocated.
ring :: proc(pearuser: ^Pearuser, kind: Tab_Kind) -> []Shown {
    members := make([dynamic]Shown, context.temp_allocator)
    if kind == .Terminal {
        append(&members, Workspace_Terminal{})
    }
    for &tab, index in pearuser.tabs {
        if tab_kind(&tab) == kind {
            append(&members, Tab_Index(index))
        }
    }
    return members[:]
}

// The grammar tab has no view rule, so none of these.
tab_view :: proc(tab: ^Tab) -> (view: View_Kind, ok: bool) {
    switch &body in tab.body {
    case listing.Listing:
        if _, renaming := body.renaming.?; renaming {
            return .Rename, true
        }
        if _, inside := listing.in_archive(&body); inside {
            return .Archive, true
        }
        return .Listing, true
    case text.Text, Lua_Overlay:
        return .Text, true
    case conf.Conf:
        return .Conf, true
    case image.Image:
        return .Image, true
    case terminal.Terminal:
        return .Terminal, true
    case grammar.Grammar:
    }
    return {}, false
}

// A listing's own, a file's, a terminal's cwd. Temp-allocated.
tab_folder :: proc(tab: ^Tab) -> (folder: string, ok: bool) {
    #partial switch &body in tab.body {
    case listing.Listing:
        return strings.clone(ui.path_string(&body.directory), context.temp_allocator), true
    case terminal.Terminal:
        return terminal.folder(&body)
    }
    path := tab_path(tab) or_return
    context.allocator = context.temp_allocator
    return filepath.dir(path), true
}

// A text tab writes its file, the user's Lua loaded again when it is that; the overlay saves
// through libpearline. What to say, or the problem.
// (hole host-text-open) saving pearline.lua loads it again; a host text save both apps call.
tab_save :: proc(pearuser: ^Pearuser, index: Tab_Index) -> (said: string, ok: bool) {
    #partial switch &body in pearuser.tabs[index].body {
    case text.Text:
        said = text.save(&body) or_return
        if ui.path_string(&body.path) != host.user_lua_path(pearuser) {
            return said, true
        }
        told := make([dynamic]string, context.temp_allocator)
        append(&told, said)
        append(&told, ..host.user_lua_load(pearuser))
        return strings.join(told[:], "; ", context.temp_allocator), true
    case Lua_Overlay:
        return host.overlay_save(pearuser, &body.text)
    }
    return fmt.tprintf("tab %d has nothing to save", int(index) + 1), false
}

tab_draw :: proc(pearuser: ^Pearuser, index: Tab_Index) {
    switch &body in pearuser.tabs[index].body {
    case listing.Listing:
        body.list.shape = folder_shape(&pearuser.configuration, ui.path_string(&body.directory))
        listing.globs_set(&body, request_globs(pearuser))
        if file, opened := listing.draw(pearuser, &body, unsaved_paths(pearuser)); opened {
            listing_file_open(pearuser, index, &body, file)
        }
        request_name_take(pearuser, &body)
    case text.Text:
        text.draw(pearuser, &body)
    case Lua_Overlay:
        text.draw(pearuser, &body.text)
    case conf.Conf:
        conf.draw(pearuser, &body)
    case image.Image:
        image.draw(pearuser, &body)
    case terminal.Terminal:
        if bytes, refused := terminal.draw(pearuser, &body); refused {
            paste_ask(pearuser, pearuser.tabs[index].number, bytes)
        }
    case grammar.Grammar:
        if language, chosen := grammar.draw(pearuser, &body, host.slots_used(&pearuser.grammar_builds)); chosen {
            grammar_build(pearuser, language)
        }
    }
}

// In an archive, a file is extracted first. An archive is gone into, as a folder is. In an open or
// save file dialog, a file entered is the answer.
@(private = "file")
listing_file_open :: proc(pearuser: ^Pearuser, index: Tab_Index, shown: ^listing.Listing, file: string) {
    contents, inside := listing.in_archive(shown)
    if request, answering := pearuser.request.?; answering && request.ask.kind != .Open_Folder && !inside {
        if problem, answered := request_answer(pearuser, {file}); !answered {
            host.say(pearuser, problem)
        }
    } else if inside {
        extraction_ask(pearuser, contents, file)
    } else if view_for_path(&pearuser.configuration, file) == .Archive {
        archive_open(pearuser, pearuser.tabs[index].number, ui.path_string(&shown.directory), file)
    } else {
        tab_open(pearuser, file)
    }
}

// A terminal and the grammar tab have none; tab_folder gives a terminal's cwd.
tab_path :: proc(tab: ^Tab) -> (path: string, ok: bool) {
    switch &body in tab.body {
    case listing.Listing:
        return ui.path_string(&body.directory), true
    case text.Text:
        return ui.path_string(&body.path), true
    case Lua_Overlay:
        return ui.path_string(&body.text.path), true
    case conf.Conf:
        return body.path, true
    case image.Image:
        return ui.path_string(&body.path), true
    case terminal.Terminal, grammar.Grammar:
    }
    return "", false
}

// An unsaved text's name has a * after it.
tab_name :: proc(tab: ^Tab) -> string {
    if overlay, is_overlay := &tab.body.(Lua_Overlay); is_overlay {
        return fmt.tprintf("%s-overlay%s", filepath.stem(ui.path_string(&overlay.text.path)), unsaved_mark(&overlay.text))
    }
    if shown, is_text := &tab.body.(text.Text); is_text {
        return fmt.tprintf("%s%s", filepath.base(ui.path_string(&shown.path)), unsaved_mark(shown))
    }
    if path, ok := tab_path(tab); ok {
        return filepath.base(path)
    }
    if _, is_grammar := tab.body.(grammar.Grammar); is_grammar {
        return "grammars"
    }
    return "terminal"
}

@(private = "file")
unsaved_mark :: proc(shown: ^text.Text) -> string {
    return text.modified(shown) ? "*" : ""
}

// The paths of the texts changed and not saved. Temp-allocated.
unsaved_paths :: proc(pearuser: ^Pearuser) -> []string {
    paths := make([dynamic]string, context.temp_allocator)
    for &tab in pearuser.tabs {
        if shown, is_text := tab_text(&tab); is_text && text.modified(shown) {
            append(&paths, ui.path_string(&shown.path))
        }
    }
    return paths[:]
}

// Every ring in Tab_Kind's order, each in its kind's color. A click shows a tab. When they do not
// all fit, the row starts as far left as still shows the shown tab.
tab_row_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    ctx := pearuser.ctx
    Row_Tab :: struct {
        member: Shown,
        kind:   Tab_Kind,
        label:  string,
    }
    shown_ring := shown_kind(pearuser)
    row := make([dynamic]Row_Tab, context.temp_allocator)
    shown_at := 0
    for kind in Tab_Kind {
        for member, position in ring(pearuser, kind) {
            if member == pearuser.shown {
                shown_at = len(row)
            }
            append(&row, Row_Tab{member, kind, ring_label(pearuser, member, position + 1, kind == shown_ring)})
        }
    }
    first := shown_at
    used := i32(0)
    for ; first >= 0; first -= 1 {
        used += ui.text_width(nil, row[first].label) + 3
        if used > rect.w {
            break
        }
    }
    first = min(first + 1, shown_at)
    clear(&pearuser.tab_buttons)
    text_color := ctx.style.colors[.TEXT]
    defer ctx.style.colors[.TEXT] = text_color
    left := rect.x
    for entry, index in row[first:] {
        columns := ui.text_width(nil, entry.label) + 2
        if left + columns > rect.x + rect.w {
            break
        }
        button := mu.Rect{left, rect.y, columns, 1}
        if tab, is_tab := entry.member.(Tab_Index); is_tab {
            append(&pearuser.tab_buttons, Tab_Button{button, tab})
        }
        ctx.style.colors[.TEXT] = ui.color(ui.palette(pearuser)[KIND_COLORS[entry.kind]])
        mu.layout_set_next(ctx, button, false)
        mu.push_id(ctx, uintptr(first + index))
        if .SUBMIT in ui.text_button(pearuser, entry.label, lit = entry.member == pearuser.shown) {
            pearuser.shown = entry.member
        }
        mu.pop_id(ctx)
        left += columns + 1
    }
}

// Wide, in the shown ring: its number and name, ↻ when it follows the workspace. Narrow: its
// number, * when unsaved.
@(private = "file")
ring_label :: proc(pearuser: ^Pearuser, member: Shown, number: int, wide: bool) -> string {
    index, is_tab := member.(Tab_Index)
    switch {
    case !is_tab && wide:
        return fmt.tprintf("%d workspace", number)
    case !is_tab:
        return fmt.tprintf("%d", number)
    }
    tab := &pearuser.tabs[index]
    if !wide {
        return fmt.tprintf("%d%s", number, tab_unsaved(tab) ? "*" : "")
    }
    label := fmt.tprintf("%d %s", number, tab_name(tab))
    if !tab.locked {
        label = fmt.tprintf("%s ↻", label)
    }
    return label
}

@(private = "file")
tab_unsaved :: proc(tab: ^Tab) -> bool {
    shown, is_text := tab_text(tab)
    return is_text && text.modified(shown)
}

shown_listing :: proc(pearuser: ^Pearuser) -> (shown: ^listing.Listing, problem: string, ok: bool) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        if body, is_listing := &pearuser.tabs[index].body.(listing.Listing); is_listing {
            return body, "", true
        }
    }
    return nil, "the shown tab is not a listing", false
}

// The shown listing goes there, else a tab opens on it.
folder_open :: proc(pearuser: ^Pearuser, folder: string) {
    if shown, _, is_listing := shown_listing(pearuser); is_listing {
        listing.go(shown, folder)
        return
    }
    tab_open(pearuser, folder)
}
