// A text file in a tab: helix's document (../helix) in cells.
package text

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import shapes "libs:libshapes/src"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"
import "../conf"
import "../grammar"
import "../helix"

Text :: struct {
    id:        u64,  // host.text_open's, unique while the app runs; 0 for a text opened otherwise
    path:      ui.Path,
    document:  ^helix.Document,
    top_line:  int,  // the first line shown
    left_cell: int,  // the first cell shown
    rows:      int,   // shown at the last draw; a page moves by them
    clicked:   time.Tick,
    dragging:  bool,
    moved:     bool,  // the caret moved since the last draw, which scrolls to it
    is_forms: bool,  // judged forms when it opened: it cannot be saved while a piece is broken
    caret_centered: bool,  // a caret moved by an op takes its line to the view's middle
    servers:   Maybe(^helix.Language_Servers),  // its language's servers follow it, once served
    completing: bool,  // its servers' completions open as it is typed
    completion: Maybe(^Completion),
    typed_mark: Maybe(Typed_Mark),
    hovering:  bool,  // what its servers say of the name the mouse rests on shows
    hover:     Maybe(Hover),
    one_line:  bool,  // a name: a line break typed or put in is dropped
    found:     [dynamic]helix.Range,  // a find's matches, lit while it is up
    diagnostics_held: Maybe(Diagnostics_Held),
    written:   time.Time,  // its file's change time when last read or written; zero for no file
}

// Its servers' diagnostics, against its text at revision.
Diagnostics_Held :: struct {
    version, revision: u64,
    found:             []helix.Diagnostic,
}

// Where a text op takes the caret, by its name in an op's line.
Target :: enum {
    Left,
    Right,
    Up,
    Down,
    Word_Previous,
    Word_Next,
    Paragraph_Previous,
    Paragraph_Next,
    Line_Start,
    Line_End,
    Page_Up,
    Page_Down,
    Text_Start,
    Text_End,
}

// What an op's line names, for helix's syntax steps and objects.
@(private = "file")
SYNTAX_STEPS := [helix.Syntax_Step]string {
    .Expand           = "expand",
    .Shrink           = "shrink",
    .Next_Sibling     = "next_sibling",
    .Previous_Sibling = "previous_sibling",
}

@(private = "file")
OBJECTS := [helix.Object]string {
    .Function    = "function",
    .Class       = "class",
    .Parameter   = "parameter",
    .Comment     = "comment",
    .Test        = "test",
    .Entry       = "entry",
    .Xml_Element = "xml_element",
    .Pair        = "pair",
}

@(private = "file")
OBJECT_PARTS := [helix.Object_Part]string {
    .Inside = "inside",
    .Around = "around",
}

syntax_step_read :: proc(name: string) -> (step: helix.Syntax_Step, ok: bool) {
    return name_read(SYNTAX_STEPS, name)
}

object_read :: proc(name: string) -> (object: helix.Object, ok: bool) {
    return name_read(OBJECTS, name)
}

object_part_read :: proc(name: string) -> (part: helix.Object_Part, ok: bool) {
    return name_read(OBJECT_PARTS, name)
}

// Joined by commas. Temp-allocated.
syntax_step_names :: proc() -> string {
    return names_join(SYNTAX_STEPS)
}

object_names :: proc() -> string {
    return names_join(OBJECTS)
}

object_part_names :: proc() -> string {
    return names_join(OBJECT_PARTS)
}

@(private = "file")
names_join :: proc(names: [$Kind]string) -> string {
    names := names
    return strings.join(slice.enumerated_array(&names), ", ", context.temp_allocator)
}

@(private = "file")
name_read :: proc(names: [$Kind]string, name: string) -> (kind: Kind, ok: bool) {
    for each_name, each in names {
        if each_name == name {
            return each, true
        }
    }
    return
}

@(private = "file")
TARGETS := [Target]struct {
    name:    string,
    motion:  helix.Motion,
    by_page: bool,
}{
    .Left               = {"left", .Character_Left, false},
    .Right              = {"right", .Character_Right, false},
    .Up                 = {"up", .Line_Up, false},
    .Down               = {"down", .Line_Down, false},
    .Word_Previous      = {"word_previous", .Word_Start_Previous, false},
    .Word_Next          = {"word_next", .Word_End_Next, false},
    .Paragraph_Previous = {"paragraph_previous", .Paragraph_Previous, false},
    .Paragraph_Next     = {"paragraph_next", .Paragraph_Next, false},
    .Line_Start         = {"line_start", .Line_Start, false},
    .Line_End           = {"line_end", .Line_End, false},
    .Page_Up            = {"page_up", .Line_Up, true},
    .Page_Down          = {"page_down", .Line_Down, true},
    .Text_Start         = {"text_start", .Document_Start, false},
    .Text_End           = {"text_end", .Document_End, false},
}

target_read :: proc(name: string) -> (target: Target, ok: bool) {
    for entry, each in TARGETS {
        if entry.name == name {
            return each, true
        }
    }
    return
}

// Every target's name, joined by commas. Temp-allocated.
target_names :: proc() -> string {
    names: [len(Target)]string
    for entry, each in TARGETS {
        names[each] = entry.name
    }
    return strings.join(names[:], ", ", context.temp_allocator)
}

TEXT_BYTES_MAX :: 64 * 1024 * 1024  // a bigger file is not opened

// path's file into text, unless it is too big or not UTF-8: helix would take it as empty, and a
// save would wipe it. The problem, else "".
open :: proc(text: ^Text, path: string) -> (problem: string) {
    contents: string
    contents, problem = file_read(path, &text.written)
    if problem == "" {
        open_contents(text, path, contents)
    }
    return
}

// Its file read again as one undo step, counted as saved. The problem, else "".
reload :: proc(text: ^Text) -> (problem: string) {
    contents: string
    contents, problem = file_read(ui.path_string(&text.path), &text.written)
    if problem == "" {
        replace_diffed(text, contents)
        helix.saved(text.document)
    }
    return
}

// How many of its lines its file does not hold, and how many of the file's it does not; the edits
// a reload drops, near enough.
lines_differing :: proc(text: ^Text) -> int {
    bytes, problem := os.read_entire_file(ui.path_string(&text.path), context.temp_allocator)
    if problem != nil {
        return 0
    }
    counts := make(map[string]int, context.temp_allocator)
    for line in strings.split_lines(contents(text), context.temp_allocator) {
        counts[line] += 1
    }
    for line in strings.split_lines(string(bytes), context.temp_allocator) {
        counts[line] -= 1
    }
    differing := 0
    for _, count in counts {
        differing += abs(count)
    }
    return differing
}

// path's contents, temp-allocated, and when they were written; the problem, else "".
@(private = "file")
file_read :: proc(path: string, written: ^time.Time) -> (contents, problem: string) {
    info, stat_problem := os.stat(path, context.temp_allocator)
    if stat_problem != nil {
        return "", fmt.tprintf("cannot open %s: %s", path, os.error_string(stat_problem))
    }
    if info.size > TEXT_BYTES_MAX {
        return "", fmt.tprintf("%s is over %d MB, so it is not opened", path, TEXT_BYTES_MAX / (1024 * 1024))
    }
    bytes, read_problem := os.read_entire_file(path, context.temp_allocator)
    if read_problem != nil {
        return "", fmt.tprintf("cannot open %s: %s", path, os.error_string(read_problem))
    }
    if !utf8.valid_string(string(bytes)) {
        return "", fmt.tprintf("%s is not UTF-8 text, so it is not opened", path)
    }
    written^ = info.modification_time
    return string(bytes), ""
}

// Shows contents, which no file holds as they are; path names it.
open_contents :: proc(text: ^Text, path, contents: string) {
    ui.path_set(&text.path, path)
    text.document = helix.open(contents)
}

// name, for typing a new one in, the caret at its end. path is the file it names.
open_name :: proc(text: ^Text, path, name: string) {
    open_contents(text, path, name)
    text.one_line = true
    move(text, .Text_End)
}

// The text becomes contents, the caret on the line it was on, counted as saved; undo starts over.
contents_replace :: proc(text: ^Text, contents: string) {
    line := caret_line(text)
    helix.replace_whole(text.document, contents)
    go_to_line(text, line)
}

// Changed since it was opened or saved.
modified :: proc(text: ^Text) -> bool {
    return helix.modified(text.document)
}

// Temp-allocated.
contents :: proc(text: ^Text) -> string {
    return helix.text(text.document, context.temp_allocator)
}

// Where the caret is, how long the text is, the grammar coloring it, and the diagnostic on the
// caret's line or closest to it, with the counts. Temp-allocated.
status :: proc(text: ^Text) -> string {
    head := caret(text)
    parts := make([dynamic]string, context.temp_allocator)
    append(&parts, fmt.tprintf("line %d of %d, column %d", head.line + 1, helix.line_count(text.document), head.column + 1))
    if language, colored := helix.syntax_language(text.document); colored {
        append(&parts, language)
    }
    found := diagnostics(text)
    if len(found) == 0 {
        return strings.join(parts[:], "  ", context.temp_allocator)
    }
    closest := found[0]
    for each in found[1:] {
        if abs(each.line - head.line) < abs(closest.line - head.line) {
            closest = each
        }
    }
    first_line, _, _ := strings.partition(closest.message, "\n")
    append(&parts, fmt.tprintf("· %d: %s", closest.line + 1, first_line))
    counts: [helix.Severity]int
    for each in found {
        counts[each.severity] += 1
    }
    for severity in ([?]helix.Severity{.Error, .Warning}) {
        if counts[severity] > 0 {
            append(&parts, fmt.tprintf("%d %s%s", counts[severity], SEVERITY_NAMES[severity], counts[severity] == 1 ? "" : "s"))
        }
    }
    return strings.join(parts[:], "  ", context.temp_allocator)
}

SEVERITY_NAMES := [helix.Severity]string {
    .Error       = "error",
    .Warning     = "warning",
    .Information = "information",
    .Hint        = "hint",
}

// The base16 slot a line number takes from its worst diagnostic.
@(private = "file")
SEVERITY_SLOTS := [helix.Severity]u8 {
    .Error       = 0x8,
    .Warning     = 0xA,
    .Information = 0xD,
    .Hint        = 0xC,
}

// Its servers', in order of where they start; none when no server follows it. Taken again only
// once they or the text changed, and valid until then.
diagnostics :: proc(text: ^Text) -> []helix.Diagnostic {
    servers, served := text.servers.?
    if !served {
        return {}
    }
    version, revision := helix.language_servers_diagnostics_version(servers), helix.revision(text.document)
    if held, has := text.diagnostics_held.?; has && held.version == version && held.revision == revision {
        return held.found
    }
    diagnostics_drop(text)
    found := helix.language_servers_diagnostics(servers, text.document)
    text.diagnostics_held = Diagnostics_Held{version, revision, found}
    return found
}

@(private = "file")
diagnostics_drop :: proc(text: ^Text) {
    held := text.diagnostics_held.? or_else {}
    for each in held.found {
        delete(each.message)
    }
    delete(held.found)
    text.diagnostics_held = nil
}

// The caret goes to the start of the first diagnostic past it, from the last to the first. false,
// and it stays, with none.
diagnostic_next :: proc(text: ^Text) -> bool {
    found := diagnostics(text)
    if len(found) == 0 {
        return false
    }
    head := int(primary_range(text).head)
    for each in found {
        if at := char_of(text.document, {each.line, each.column}); at > head {
            return caret_put(text, at)
        }
    }
    return caret_put(text, char_of(text.document, {found[0].line, found[0].column}))
}

// The caret goes to the start of the last diagnostic before it, from the first to the last. false,
// and it stays, with none.
diagnostic_previous :: proc(text: ^Text) -> bool {
    found := diagnostics(text)
    if len(found) == 0 {
        return false
    }
    head := int(primary_range(text).head)
    #reverse for each in found {
        if at := char_of(text.document, {each.line, each.column}); at < head {
            return caret_put(text, at)
        }
    }
    last := found[len(found) - 1]
    return caret_put(text, char_of(text.document, {last.line, last.column}))
}

@(private)
caret_put :: proc(text: ^Text, at: int) -> bool {
    helix.commit(text.document)
    helix.select(text.document, at, at)
    text.moved = true
    return true
}

// Counted from 0.
caret_line :: proc(text: ^Text) -> int {
    return caret(text).line
}

// The primary range's head.
caret :: proc(text: ^Text) -> Position {
    return position_of(text.document, int(primary_range(text).head))
}

@(private = "file")
primary_range :: proc(text: ^Text) -> helix.Range {
    return helix.range(text.document, helix.primary(text.document))
}

// From now on the language servers languages.toml gives its path follow it, rooted within
// workspace.
serve :: proc(text: ^Text, servers: ^helix.Language_Servers, workspace: string) {
    text.servers = servers
    helix.language_servers_open(servers, text.document, ui.path_string(&text.path), workspace)
}

// Its changes since the last sync go to its servers.
sync :: proc(text: ^Text) {
    if servers, served := text.servers.?; served {
        helix.language_servers_sync(servers, text.document)
    }
}

close :: proc(text: ^Text) {
    completion_close(text)
    hover_close(text)
    if servers, served := text.servers.?; served {
        helix.language_servers_close(servers, text.document)
    }
    helix.close(text.document)
    diagnostics_drop(text)
    delete(text.found)
}

// Colored by helix's syntax of the language from now on, in place of any before. Temp-allocated.
highlight :: proc(text: ^Text, language: grammar.Language) -> (problem: string, ok: bool) {
    return helix.syntax_start(text.document, language.name)
}

colored :: proc(text: ^Text) -> bool {
    _, has := helix.syntax_language(text.document)
    return has
}

// What it says goes to the status line.
save :: proc(text: ^Text) -> (said: string, ok: bool) {
    path := ui.path_string(&text.path)
    bytes := contents(text)
    if text.is_forms {
        for piece in conf.cut(path, bytes) {
            if broken, is_broken := piece.kind.(conf.Broken); is_broken {
                return fmt.tprintf("not saved: %s", broken.problem), false
            }
        }
    }
    if problem := ui.file_replace_with_string(path, bytes); problem != nil {
        return fmt.tprintf("cannot save %s: %s", path, os.error_string(problem)), false
    }
    text.written, _ = os.modification_time_by_path(path)
    helix.saved(text.document)
    if servers, served := text.servers.?; served {
        helix.language_servers_saved(servers, text.document)
    }
    return fmt.tprintf("saved %s", path), true
}

// Its file's change on disk passed over: a save writes over it.
disk_change_kept :: proc(text: ^Text) {
    text.written, _ = os.modification_time_by_path(ui.path_string(&text.path))
}

// Whether its file changed on disk since it was last read or written.
changed_on_disk :: proc(text: ^Text) -> bool {
    if text.written == {} {
        return false
    }
    now, problem := os.modification_time_by_path(ui.path_string(&text.path))
    return problem == nil && now != text.written
}

// Formatted by languages.toml's formatter, else by its servers, in place of any format asked
// before; format_take applies it. false for a text no server follows.
format :: proc(text: ^Text, indent: helix.Indent) -> bool {
    servers := text.servers.? or_return
    return helix.language_servers_format(servers, text.document, indent)
}

// The format asked for, once it came. Temp-allocated.
format_take :: proc(text: ^Text) -> (reply: helix.Reply(helix.Formatted), ok: bool) {
    servers := text.servers.? or_return
    reply = helix.language_servers_format_take(servers, text.document, context.temp_allocator) or_return
    if _, formatted := reply.(helix.Formatted); formatted {
        changed(text)
    }
    return reply, true
}

// Its text becomes after, as one undo step, changed only where a diff finds it differs.
replace_diffed :: proc(text: ^Text, after: string) {
    helix.replace_diffed(text.document, after)
    changed(text)
}

// Changed by something other than typing: a list or hover shown no longer fits it.
@(private = "file")
changed :: proc(text: ^Text) {
    completion_close(text)
    text.moved = true
}

// Whether languages.toml's auto-format asks for it to be formatted as it is saved.
formats_on_save :: proc(text: ^Text) -> bool {
    return helix.language_servers_formats_on_save(text.document)
}

// The selected text; none when nothing is selected. Temp-allocated.
selection :: proc(text: ^Text) -> (selected: string, ok: bool) {
    range := primary_range(text)
    if range.anchor == range.head {
        return
    }
    return helix.selected_text(text.document, context.temp_allocator), true
}

// In place of each selection, or at each caret; one undo step. A value with as many lines as
// there are selections puts one in each.
selection_replace :: proc(text: ^Text, value: string) {
    kept := line_kept(text, value)
    lines := strings.split_lines(strings.trim_suffix(kept, "\n"), context.temp_allocator)
    count := helix.range_count(text.document)
    if count < 2 || len(lines) != count {
        edit(text, kept)
        return
    }
    helix.replace_each(text.document, lines)
    changed(text)
}

// The primary range's anchor and head, in chars.
primary_ends :: proc(text: ^Text) -> (anchor, head: int) {
    range := primary_range(text)
    return int(range.anchor), int(range.head)
}

// It takes typed text while it has focus or nothing has, except with alt held: alt chords are
// binds. A pasted text is typed in, often with ctrl still held. Its other keys are text ops,
// bound in pearuser.conf.
draw :: proc(app: ^ui.App, text: ^Text) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    area := mu.layout_next(ctx)
    id := mu.get_id(ctx, uintptr(text))
    mu.update_control(ctx, id, area, {.HOLD_FOCUS})
    body := body_of(text, area)
    gutter := body.x - area.x
    text.rows = int(body.h)
    if (ctx.focus_id == id || ctx.focus_id == 0) && .ALT not_in ctx.key_down_bits {
        type_in(text, strings.to_string(ctx.text_input))
    }
    if mouse_take(app, text, body) || text.moved {
        follow(text, int(body.h), int(body.w))
    }
    if text.moved && text.caret_centered {
        center(text, int(body.h))
    }
    hover_follow(app, text, body)
    text.moved = false
    completion_update(text)
    lines_draw(app, text, area, body, gutter)
    completion_draw(app, text, body)
    hover_draw(app, text, body)
}

// Where its lines are drawn in area: right of the line numbers.
body_of :: proc(text: ^Text, area: mu.Rect) -> mu.Rect {
    gutter := i32(len(fmt.tprint(helix.line_count(text.document)))) + 1
    return {area.x + gutter, area.y, max(area.w - gutter, 1), area.h}
}

// Typing joins one undo step until whitespace or a text op.
type_in :: proc(text: ^Text, typed_text: string) {
    typed := line_kept(text, typed_text)
    if typed == "" {
        return
    }
    helix.insert(text.document, typed)
    if strings.index_any(typed, " \t\n") >= 0 {
        helix.commit(text.document)
    }
    completion_typed(text, typed)
    text.moved = true
}

// value, its line breaks dropped in a one-line text. Temp-allocated.
@(private = "file")
line_kept :: proc(text: ^Text, value: string) -> string {
    if !text.one_line {
        return value
    }
    kept, _ := strings.remove_all(value, "\n", context.temp_allocator)
    kept, _ = strings.remove_all(kept, "\r", context.temp_allocator)
    return kept
}

// value in place of each range, as one undo step.
@(private = "file")
edit :: proc(text: ^Text, value: string) {
    helix.commit(text.document)
    helix.insert(text.document, value)
    helix.commit(text.document)
    text.moved = true
}

@(private = "file")
reach :: proc(text: ^Text, target: Target) -> (motion: helix.Motion, count: int) {
    entry := TARGETS[target]
    return entry.motion, entry.by_page ? max(text.rows - 1, 1) : 1
}

// One caret on each range's head, gone to target.
move :: proc(text: ^Text, target: Target) {
    motion, count := reach(text, target)
    helix.commit(text.document)
    helix.move(text.document, motion, count)
    text.moved = true
}

// Each range's head goes to target; its anchor stays.
extend :: proc(text: ^Text, target: Target) {
    motion, count := reach(text, target)
    helix.commit(text.document)
    helix.extend(text.document, motion, count)
    text.moved = true
}

// Each range's text, or a caret's up to target, as one undo step. false when nothing went.
delete_to :: proc(text: ^Text, target: Target) -> bool {
    motion, count := reach(text, target)
    helix.commit(text.document)
    deleted := helix.delete(text.document, motion, count)
    helix.commit(text.document)
    text.moved = true
    return deleted
}

// The selected text, as one undo step. false when nothing is selected.
selection_delete :: proc(text: ^Text) -> bool {
    if _, selected := selection(text); !selected {
        return false
    }
    return delete_to(text, .Left)
}

// A line ending, then the caret's line's indent, in place of each range.
new_line :: proc(text: ^Text) {
    edit(text, strings.concatenate({helix.line_ending(text.document), line_indent(helix.line(text.document, caret_line(text)))}, context.temp_allocator))
}

// Each range takes a step through the syntax tree.
syntax_step :: proc(text: ^Text, step: helix.Syntax_Step) -> helix.Selecting {
    helix.commit(text.document)
    text.moved = true
    return helix.syntax_step(text.document, step)
}

// Each range becomes the part of the object at its head.
select_object :: proc(text: ^Text, object: helix.Object, part: helix.Object_Part) -> helix.Selecting {
    helix.commit(text.document)
    text.moved = true
    return helix.select_object(text.document, object, part)
}

// One caret, on the primary range's head.
collapse :: proc(text: ^Text) {
    head := int(primary_range(text).head)
    helix.commit(text.document)
    helix.select(text.document, head, head)
    text.moved = true
}

select_all :: proc(text: ^Text) {
    helix.commit(text.document)
    helix.select_all(text.document)
    text.moved = true
}

// The lines the ranges are on are commented, or uncommented when they all are; one undo step.
comment_toggle :: proc(text: ^Text) {
    helix.commit(text.document)
    helix.comment_toggle(text.document)
    helix.commit(text.document)
    text.moved = true
}

// An indent unit in place of each range: the one the text uses, else indent's. One undo step.
insert_indent :: proc(text: ^Text, indent: helix.Indent) {
    helix.commit(text.document)
    helix.insert_indent(text.document, indent)
    helix.commit(text.document)
    text.moved = true
}

// Each non-blank line the ranges are on gets one more indent unit; one undo step.
indent_lines :: proc(text: ^Text, indent: helix.Indent) {
    helix.commit(text.document)
    helix.indent_lines(text.document, indent)
    helix.commit(text.document)
    text.moved = true
}

// Each line the ranges are on loses up to one indent unit; one undo step.
dedent_lines :: proc(text: ^Text, indent: helix.Indent) {
    helix.commit(text.document)
    helix.dedent_lines(text.document, indent)
    helix.commit(text.document)
    text.moved = true
}

// The lines the ranges are on swap with the line beyond them; one undo step. false, and nothing
// moves, at the text's end.
lines_move :: proc(text: ^Text, direction: helix.Line_Direction) -> bool {
    helix.commit(text.document)
    moved := helix.lines_move(text.document, direction)
    helix.commit(text.document)
    text.moved = true
    return moved
}

// The lines the ranges are on are copied beside themselves; one undo step.
lines_duplicate :: proc(text: ^Text, direction: helix.Line_Direction) {
    helix.commit(text.document)
    helix.lines_duplicate(text.document, direction)
    helix.commit(text.document)
    text.moved = true
}

// The caret's line and its line ending, as one range.
line_select :: proc(text: ^Text) {
    document := text.document
    line := caret_line(text)
    end := line + 1 < helix.line_count(document) ? helix.line_start(document, line + 1) : helix.char_count(document)
    helix.commit(document)
    helix.select(document, helix.line_start(document, line), end)
    text.moved = true
}

// The caret's line and its line ending. Temp-allocated.
caret_line_text :: proc(text: ^Text) -> string {
    return strings.concatenate({helix.line(text.document, caret_line(text)), helix.line_ending(text.document)}, context.temp_allocator)
}

// false when there was nothing to undo.
undo :: proc(text: ^Text) -> bool {
    helix.commit(text.document)
    text.moved = true
    return helix.undo(text.document)
}

// false when there was nothing to redo.
redo :: proc(text: ^Text) -> bool {
    helix.commit(text.document)
    text.moved = true
    return helix.redo(text.document)
}

// A click puts the caret, shift+click selects to it, a double click selects a word, a drag
// selects. The wheel scrolls three lines a notch.
@(private = "file")
mouse_take :: proc(app: ^ui.App, text: ^Text, body: mu.Rect) -> (moved: bool) {
    ctx := app.ctx
    document := text.document
    if mu.mouse_over(ctx, body) {
        text.top_line = clamp(text.top_line + int(ctx.scroll_delta.y) * 3 / 8, 0, helix.line_count(document) - 1)
        ctx.scroll_delta.y = 0
    }
    if .LEFT in ctx.mouse_pressed_bits && mu.mouse_over(ctx, body) {
        helix.commit(document)
        at := char_under(text, body, ctx.mouse_pos)
        switch {
        case time.tick_since(text.clicked) < ui.DOUBLE_CLICK:
            helix.select_word(document, at)
        case .SHIFT in ctx.key_down_bits:
            helix.select(document, int(primary_range(text).anchor), at)
        case:
            helix.select(document, at, at)
        }
        text.clicked, text.dragging = time.tick_now(), true
        return true
    }
    if text.dragging && .LEFT in ctx.mouse_down_bits && ctx.mouse_delta != {} {
        helix.select(document, int(primary_range(text).anchor), char_under(text, body, ctx.mouse_pos))
        return true
    }
    text.dragging = text.dragging && .LEFT in ctx.mouse_down_bits
    return false
}

@(private = "file")
char_under :: proc(text: ^Text, body: mu.Rect, mouse: mu.Vec2) -> int {
    line := clamp(text.top_line + int(mouse.y - body.y), 0, helix.line_count(text.document) - 1)
    cell := text.left_cell + int(mouse.x - body.x)
    return char_of(text.document, {line, column_at(line_runes(text.document, line, max(cell + 1, 0)), cell)})
}

LINES_ABOVE :: 3  // shown above a line gone to

// One caret at the start of line, counted from 0, with a few lines shown above it.
go_to_line :: proc(text: ^Text, line: int) {
    go_to(text, {line, 0})
}

// One caret at position, counted from 0, with a few lines shown above it.
go_to :: proc(text: ^Text, position: Position) {
    start := char_of(text.document, position)
    helix.select(text.document, start, start)
    text.top_line = max(caret_line(text) - LINES_ABOVE, 0)
    text.moved = true
}

// From now on, a caret moved by an op takes its line to the view's middle.
center_caret :: proc(text: ^Text) {
    text.caret_centered = true
    text.moved = true
}

uncenter_caret :: proc(text: ^Text) {
    text.caret_centered = false
}

// Scrolls just far enough that the primary caret shows.
@(private = "file")
follow :: proc(text: ^Text, rows, columns: int) {
    head := caret(text)
    cell := cell_of(text.document, head)
    text.top_line = clamp(text.top_line, head.line - rows + 1, head.line)
    text.left_cell = clamp(text.left_cell, cell - columns + 1, cell)
}

@(private = "file")
center :: proc(text: ^Text, rows: int) {
    text.top_line = max(caret(text).line - rows / 2, 0)
}

// A range's ends in order, and its head.
@(private = "file")
Shown_Range :: struct {
    start, end, head: Position,
}

@(private)
shown_ranges :: proc(document: ^helix.Document) -> []Shown_Range {
    shown := make([]Shown_Range, helix.range_count(document), context.temp_allocator)
    for &range, index in shown {
        given := helix.range(document, index)
        range = {position_of(document, int(min(given.anchor, given.head))), position_of(document, int(max(given.anchor, given.head))), position_of(document, int(given.head))}
    }
    return shown
}

// Line numbers in the gutter, then each shown line up to the right edge, colored by its grammar,
// with a find's lit matches, its selections and carets.
@(private = "file")
lines_draw :: proc(app: ^ui.App, text: ^Text, area, body: mu.Rect, gutter: i32) {
    ctx := app.ctx
    document := text.document
    colors := ctx.style.colors
    dim := ui.color(ui.palette(app)[3])
    lit := ui.color(shapes.mix(ui.palette(app)[0], ui.palette(app)[0xA], 1, 3))
    spans := helix.spans(document, text.top_line, text.top_line + int(body.h))
    ranges := shown_ranges(document)
    worst := worst_severities(text, int(body.h))
    mu.push_clip_rect(ctx, area)
    defer mu.pop_clip_rect(ctx)
    for row in 0 ..< int(body.h) {
        line := text.top_line + row
        if line >= helix.line_count(document) {
            break
        }
        y := body.y + i32(row)
        number_color := dim
        if severity, marked := worst[row].?; marked {
            number_color = ui.color(ui.palette(app)[SEVERITY_SLOTS[severity]])
        }
        mu.draw_text(ctx, nil, fmt.tprintf("%*d", gutter - 1, line + 1), {area.x, y}, number_color)
        runes := line_runes(document, line, text.left_cell + int(body.w) + 1)  // one past the edge, so a line cut there never ends in view
        starts := cell_starts(runes)
        line_start := helix.line_start(document, line)
        for match in found_between(text, line_start, line_start + len(runes)) {
            first := starts[clamp(int(match.anchor) - line_start, 0, len(runes))] - text.left_cell
            last := starts[clamp(int(match.head) - line_start, 0, len(runes))] - text.left_cell
            if last > max(first, 0) {
                mu.draw_rect(ctx, {body.x + i32(max(first, 0)), y, i32(last - max(first, 0)), 1}, lit)
            }
        }
        for range in ranges {
            if range.start == range.end || line < range.start.line || line > range.end.line {
                continue
            }
            first := line == range.start.line ? starts[min(range.start.column, len(runes))] : 0
            last := line == range.end.line ? starts[min(range.end.column, len(runes))] : starts[len(runes)] + 1  // the line ending shows as a cell
            shown_first := max(first - text.left_cell, 0)
            if shown_last := last - text.left_cell; shown_last > shown_first {
                mu.draw_rect(ctx, {body.x + i32(shown_first), y, i32(shown_last - shown_first), 1}, colors[.SELECTION_BG])
            }
        }
        cell_colors := line_colors(app, len(runes), line_start, &spans)
        start := 0  // the first column wholly shown
        for start < len(runes) && starts[start] < text.left_cell {
            start += 1
        }
        for start < len(runes) {
            end := start + 1
            for end < len(runes) && cell_colors[end] == cell_colors[start] {
                end += 1
            }
            run := strings.builder_make(context.temp_allocator)
            for column in start ..< end {
                for _ in starts[column] ..< starts[column + 1] {
                    strings.write_rune(&run, runes[column] < ' ' ? ' ' : runes[column])
                }
            }
            mu.draw_text(ctx, nil, strings.to_string(run), {body.x + i32(starts[start] - text.left_cell), y}, cell_colors[start])
            start = end
        }
        for range in ranges {
            column := range.head.column
            if range.head.line != line || column > len(runes) || starts[column] < text.left_cell {
                continue
            }
            at := mu.Rect{body.x + i32(starts[column] - text.left_cell), y, 1, 1}
            mu.draw_rect(ctx, at, colors[.TEXT])
            if column < len(runes) && runes[column] >= ' ' {
                mu.draw_text(ctx, nil, fmt.tprint(runes[column]), {at.x, y}, colors[.WINDOW_BG])
            }
        }
    }
}

// The worst diagnostic of each of rows lines from the top one. Temp-allocated.
@(private = "file")
worst_severities :: proc(text: ^Text, rows: int) -> []Maybe(helix.Severity) {
    worst := make([]Maybe(helix.Severity), rows, context.temp_allocator)
    for each in diagnostics(text) {
        row := each.line - text.top_line
        if row < 0 || row >= rows {
            continue
        }
        if marked, has := worst[row].?; !has || each.severity < marked {
            worst[row] = each.severity
        }
    }
    return worst
}

// Each cell of the line starting at char start: text, unless a span paints it. The spans that end
// before it are taken off spans, so lines go in order. Temp-allocated.
@(private = "file")
line_colors :: proc(app: ^ui.App, cell_count, start: int, spans: ^[]helix.Span) -> []mu.Color {
    cell_colors := make([]mu.Color, cell_count, context.temp_allocator)
    slice.fill(cell_colors, app.ctx.style.colors[.TEXT])
    palette := ui.palette(app)
    for len(spans) > 0 && int(spans[0].to) <= start {
        spans^ = spans[1:]
    }
    for span in spans {
        if int(span.from) >= start + cell_count {
            break
        }
        first := clamp(int(span.from) - start, 0, cell_count)
        last := clamp(int(span.to) - start, 0, cell_count)
        slice.fill(cell_colors[first:last], ui.color(palette[span.slot]))
    }
    return cell_colors
}
