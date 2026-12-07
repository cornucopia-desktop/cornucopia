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

Tab :: struct {
    number:     Tab_Number,
    locked:     bool,  // an unlocked listing or terminal follows the workspace
    body:       Tab_Body,
    shown_last: time.Tick,  // the last frame it was the shown tab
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

// Makes the tab and shows it, unless a tab has the file open already: that one is shown. In
// single mode a folder or an archive opens in the listing shown last, when one is open. New tabs start
// locked or not as config says.
tab_open :: proc(pearuser: ^Pearuser, given: string) {
    path, _ := filepath.clean(path_resolve(given, pearuser.workspace), context.temp_allocator)
    if index, open := file_tab(pearuser, path); open {
        pearuser.shown = index
        return
    }
    view := view_for_path(&pearuser.configuration, path)
    if index, has_listing := tab_latest(pearuser, LISTING_VIEWS); has_listing && pearuser.tab_mode == .Single && view in LISTING_VIEWS {
        shown := &pearuser.tabs[index].body.(listing.Listing)
        pearuser.shown = index
        if view == .Listing {
            listing.go(shown, path)
            return
        }
        listing.go_at(shown, filepath.dir(path), filepath.base(path))
        archive_open(pearuser, pearuser.tabs[index].number, shown.directory, path)
        return
    }
    #partial switch view {
    case .Listing:
        shown: listing.Listing
        listing.open(&shown, path)
        tab_add(pearuser, shown)
    case .Archive:
        shown: listing.Listing
        listing.open_at(&shown, filepath.dir(path), filepath.base(path))
        tab_add(pearuser, shown)
        added := pearuser.tabs[len(pearuser.tabs) - 1]
        archive_open(pearuser, added.number, added.body.(listing.Listing).directory, path)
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
            say(pearuser, fmt.tprintf("cannot read %s as an image", path))
            return
        }
        tab_add(pearuser, shown)
    case:
        say(pearuser, fmt.tprintf("no view opens %s yet", path))
    }
}

// The text, .conf or image tab with path open; the overlay is apart from its file.
@(private = "file")
file_tab :: proc(pearuser: ^Pearuser, path: string) -> (index: Tab_Index, open: bool) {
    for &tab, candidate in pearuser.tabs {
        #partial switch body in tab.body {
        case text.Text:
            open = body.path == path
        case conf.Conf:
            open = body.path == path
        case image.Image:
            open = body.path == path
        }
        if open {
            return Tab_Index(candidate), true
        }
    }
    return
}

// The text view, whatever the configured editor.
text_tab_open :: proc(pearuser: ^Pearuser, path: string) {
    shown: text.Text
    if problem := text.open(&shown, path); problem != nil {
        say(pearuser, fmt.tprintf("cannot open %s: %s", path, os.error_string(problem)))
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
        say(pearuser, fmt.tprintf("cannot open %s in %s: %s", path, editor.program, terminal.REFUSAL_TEXTS[refusal]))
        return
    }
    tab_add(pearuser, shell)
}

// The tab to its left is shown if it was, else the first, else t0.
tab_close :: proc(pearuser: ^Pearuser, index: Tab_Index) {
    tab_body_close(&pearuser.tabs[index].body)
    delete(pearuser.tabs[index].find_query)
    ordered_remove(&pearuser.tabs, int(index))
    extracted_release(pearuser)
    shown, is_tab := pearuser.shown.(Tab_Index)
    switch {
    case !is_tab || shown < index:
    case shown > index || index > 0:
        pearuser.shown = shown - 1
    case len(pearuser.tabs) > 0:
        pearuser.shown = Tab_Index(0)
    case:
        pearuser.shown = T0{}
    }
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
    if terminal.ended(&pearuser.t0) {
        terminal.close(&pearuser.t0)
        terminal.open(&pearuser.t0, pearuser.workspace)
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

// t0 is a terminal; the grammar tab has no view.
shown_view :: proc(pearuser: ^Pearuser) -> (view: View_Kind, ok: bool) {
    switch index in pearuser.shown {
    case T0:
        return .Terminal, true
    case Tab_Index:
        return tab_view(&pearuser.tabs[index])
    }
    return {}, false
}

// Each frame, after the steps that may show another tab.
tab_shown_mark :: proc(pearuser: ^Pearuser) {
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        pearuser.tabs[index].shown_last = time.tick_now()
    }
}

LISTING_VIEWS :: bit_set[View_Kind]{.Listing, .Archive, .Rename}  // a listing tab's

// The tab in one of views shown last; of those never shown, the first.
tab_latest :: proc(pearuser: ^Pearuser, views: bit_set[View_Kind]) -> (latest: Tab_Index, found: bool) {
    for &tab, index in pearuser.tabs {
        tab_kind, has_view := tab_view(&tab)
        if !has_view || tab_kind not_in views {
            continue
        }
        if !found || time.tick_diff(pearuser.tabs[latest].shown_last, tab.shown_last) > 0 {
            latest, found = Tab_Index(index), true
        }
    }
    return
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
        return body.directory, true
    case terminal.Terminal:
        return terminal.folder(&body)
    }
    path := tab_path(tab) or_return
    context.allocator = context.temp_allocator
    return filepath.dir(path), true
}

// A text tab writes its file, the user's Lua loaded again when it is that; the overlay saves
// through libpearline. What to say, or the problem.
tab_save :: proc(pearuser: ^Pearuser, index: Tab_Index) -> (said: string, ok: bool) {
    #partial switch &body in pearuser.tabs[index].body {
    case text.Text:
        said = text.save(&body) or_return
        if body.path != user_lua_path() {
            return said, true
        }
        told := make([dynamic]string, context.temp_allocator)
        append(&told, said)
        append(&told, ..user_lua_load(pearuser))
        return strings.join(told[:], "; ", context.temp_allocator), true
    case Lua_Overlay:
        return lua_overlay_save(pearuser, &body)
    }
    return fmt.tprintf("tab %d has nothing to save", int(index) + 1), false
}

tab_draw :: proc(pearuser: ^Pearuser, index: Tab_Index) {
    switch &body in pearuser.tabs[index].body {
    case listing.Listing:
        body.list.shape = folder_shape(&pearuser.configuration, body.directory)
        if file, opened := listing.draw(pearuser, &body, unsaved_paths(pearuser)); opened {
            listing_file_open(pearuser, index, &body, file)
        }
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
        if language, chosen := grammar.draw(pearuser, &body, pearuser.grammar_builds[:]); chosen {
            grammar_build(pearuser, language)
        }
    }
}

// In an archive, a file is extracted first. An archive is gone into, as a folder is.
@(private = "file")
listing_file_open :: proc(pearuser: ^Pearuser, index: Tab_Index, shown: ^listing.Listing, file: string) {
    if contents, inside := listing.in_archive(shown); inside {
        extraction_ask(pearuser, contents, file)
    } else if view_for_path(&pearuser.configuration, file) == .Archive {
        archive_open(pearuser, pearuser.tabs[index].number, shown.directory, file)
    } else {
        tab_open(pearuser, file)
    }
}

// A terminal and the grammar tab have none; tab_folder gives a terminal's cwd.
tab_path :: proc(tab: ^Tab) -> (path: string, ok: bool) {
    switch body in tab.body {
    case listing.Listing:
        return body.directory, true
    case text.Text:
        return body.path, true
    case Lua_Overlay:
        return body.text.path, true
    case conf.Conf:
        return body.path, true
    case image.Image:
        return body.path, true
    case terminal.Terminal, grammar.Grammar:
    }
    return "", false
}

// An unsaved text's name has a * after it.
tab_name :: proc(tab: ^Tab) -> string {
    if overlay, is_overlay := tab.body.(Lua_Overlay); is_overlay {
        return fmt.tprintf("%s-overlay%s", filepath.stem(overlay.text.path), unsaved_mark(&overlay.text))
    }
    if shown, is_text := tab.body.(text.Text); is_text {
        return fmt.tprintf("%s%s", filepath.base(shown.path), unsaved_mark(&shown))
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
            append(&paths, shown.path)
        }
    }
    return paths[:]
}

// Tabs from the left, each with its alt digit; t0 pinned at the right end. A click shows one.
// An unlocked tab, which follows the workspace, is marked ↻. When they do not all fit, the row
// starts as far left as still shows the shown tab. In single mode, the shown tab alone.
tab_row_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    ctx := pearuser.ctx
    if pearuser.tab_mode == .Single {
        shown_tab_draw(pearuser, rect)
        return
    }
    t0_columns := ui.text_width(nil, "t0") + 2
    t0_rect := mu.Rect{rect.x + rect.w - t0_columns, rect.y, t0_columns, 1}
    mu.layout_set_next(ctx, t0_rect, false)
    if .SUBMIT in ui.text_button(pearuser, "t0", lit = pearuser.shown == T0{}) {
        pearuser.shown = T0{}
    }
    labels := make([]string, len(pearuser.tabs), context.temp_allocator)
    for &tab, index in pearuser.tabs {
        labels[index] = tab_label(&tab, Tab_Index(index))
    }
    clear(&pearuser.tab_buttons)
    room := t0_rect.x - 1 - rect.x
    first := 0
    if shown, is_tab := pearuser.shown.(Tab_Index); is_tab {
        used := i32(0)
        for first = int(shown); first >= 0; first -= 1 {
            used += ui.text_width(nil, labels[first]) + 3
            if used > room {
                break
            }
        }
        first = min(first + 1, int(shown))
    }
    left := rect.x
    for label, index in labels[first:] {
        columns := ui.text_width(nil, label) + 2
        if left + columns > t0_rect.x - 1 {
            break
        }
        mu.layout_set_next(ctx, {left, rect.y, columns, 1}, false)
        append(&pearuser.tab_buttons, Tab_Button{{left, rect.y, columns, 1}, Tab_Index(first + index)})
        mu.push_id(ctx, uintptr(first + index))
        if .SUBMIT in ui.text_button(pearuser, label, lit = pearuser.shown == Tab_Index(first + index)) {
            pearuser.shown = Tab_Index(first + index)
        }
        mu.pop_id(ctx)
        left += columns + 1
    }
}

// Its name, after its alt digit; ↻ when it follows the workspace.
@(private = "file")
tab_label :: proc(tab: ^Tab, index: Tab_Index) -> string {
    label := tab_name(tab)
    if index < 9 {
        label = fmt.tprintf("%d %s", index + 1, label)
    }
    if !tab.locked {
        label = fmt.tprintf("%s ↻", label)
    }
    return label
}

@(private = "file")
shown_tab_draw :: proc(pearuser: ^Pearuser, rect: mu.Rect) {
    label := "t0"
    if index, is_tab := pearuser.shown.(Tab_Index); is_tab {
        label = tab_label(&pearuser.tabs[index], index)
    }
    clear(&pearuser.tab_buttons)
    mu.layout_set_next(pearuser.ctx, {rect.x, rect.y, min(ui.text_width(nil, label) + 2, rect.w), 1}, false)
    ui.text_button(pearuser, label, lit = true)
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
