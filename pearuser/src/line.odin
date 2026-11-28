// Lines shaped like eloq's: a source, then |blocks|, ?gates? and names, then a sink, each piping
// into the next. A name between steps is written and the value goes on.
package pearuser

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"

Place_Name :: distinct string
Literal :: distinct string  // a quoted source, its quotes taken off
Block :: distinct string
Gate :: distinct string

Step :: union #no_nil {
    Block,
    Gate,
    Place_Name,
}

Line_Source :: union #no_nil {
    Place_Name,
    Literal,
    Pick,
}

// pick, pick-folder or grep, and where from: the workspace, or the shown tab's folder when `.` follows.
Pick :: struct {
    kind: Pick_Kind,
    root: Pick_Root,
}

Pick_Root :: enum {
    Workspace,
    Shown_Folder,
}

PICK_SINK :: "tabs"  // where a pick line with no sink writes
PICK_BLOCK :: "pick"  // |pick|: one of the value's lines, picked in the picker

Line :: struct {
    source: Line_Source,
    steps:  [dynamic]Step,
    sink:   Place_Name,
}

// Temp-allocated.
line_parse :: proc(typed: string) -> (line: Line, problem: string, ok: bool) {
    context.allocator = context.temp_allocator
    text := strings.trim_space(typed)
    position: int
    line.source, position, problem, ok = source_read(text)
    if !ok {
        return
    }
    for {
        position = space_skip(text, position)
        if position == len(text) {
            break
        }
        opener := text[position]
        if opener != '|' && opener != '?' {
            word_end := word_end_find(text, position)
            append(&line.steps, Place_Name(text[position:word_end]))
            position = word_end
            continue
        }
        end, closed := step_end_find(text, position + 1, opener)
        if !closed {
            return line, fmt.tprintf("a step opened by %c is never closed", opener), false
        }
        step_text := strings.trim_space(text[position + 1:end])
        append(&line.steps, opener == '|' ? Step(Block(step_text)) : Step(Gate(step_text)))
        position = end + 1
    }
    if _, is_pick := line.source.(Pick); is_pick && len(line.steps) == 0 {
        line.sink = PICK_SINK
        return line, "", true
    }
    sink, ends_in_name := pop_safe(&line.steps)
    line.sink, ends_in_name = sink.(Place_Name)
    if !ends_in_name {
        return line, "a line ends in a sink", false
    }
    return line, "", true
}

// A quoted literal, a pick, or a place's name, and where it ends.
@(private = "file")
source_read :: proc(text: string) -> (source: Line_Source, end: int, problem: string, ok: bool) {
    if strings.has_prefix(text, "'") || strings.has_prefix(text, "\"") {
        literal, literal_end, closed := literal_read(text)
        if !closed {
            return source, 0, "a quoted source is never closed", false
        }
        return literal, literal_end, "", true
    }
    end = word_end_find(text, 0)
    if end == 0 {
        return source, 0, "a line starts with a source", false
    }
    kind, is_pick := pick_kind_find(text[:end])
    if !is_pick {
        return Place_Name(text[:end]), end, "", true
    }
    after := space_skip(text, end)
    if word_end_find(text, after) == after + 1 && text[after] == '.' {
        return Pick{kind, .Shown_Folder}, after + 1, "", true
    }
    return Pick{kind, .Workspace}, end, "", true
}

// (hole line-coroutine :tags lines :sev gap) a waiting line is a step index into a parsed line, not a Lua coroutine Odin resumes.
// A line stopped at a shell step until its child ends. Its arena holds the line and the value.
Waiting :: struct {
    arena: virtual.Arena,
    line:  Line,
    step:  int,  // the shell step's
    after: After,
    value: string,  // what went into it
    shell: ^Step_Run,
}

// Where a line goes on once its step's work ends.
After :: union #no_nil {
    Steps_From,
    Line_End,
}

Steps_From :: distinct int  // the first step to run, then the sink
Line_End :: struct {}  // a copy or move into the line's sink

// Runs it until it ends or reaches a shell step. A problem stops it and goes to the status line.
line_run :: proc(pearuser: ^Pearuser, line: Line) {
    switch source in line.source {
    case Literal:
        line_continue(pearuser, line, 0, string(source))
    case Pick:
        picker_open(pearuser, source, line, 0)
    case Place_Name:
        if value, problem, ok := place_read(pearuser, string(source)); ok {
            line_continue(pearuser, line, 0, value)
        } else {
            say(pearuser, problem)
        }
    }
}

// (hole pearline :tags lines :needs line-coroutine :sev gap) a line is a source, steps and a sink, not bash with ops and shorthands as ../../figlibs/libpearline/README.md says.
line_parse_run :: proc(pearuser: ^Pearuser, typed: string) {
    line, problem, ok := line_parse(typed)
    if !ok {
        say(pearuser, problem)
        return
    }
    line_run(pearuser, line)
}

// Lines whose shell step's child has ended go on.
waiting_take :: proc(pearuser: ^Pearuser) {
    for index := 0; index < len(pearuser.waiting); {
        waiting := pearuser.waiting[index]
        if !step_run_done(waiting.shell) {
            index += 1
            continue
        }
        ordered_remove(&pearuser.waiting, index)
        waiting_finish(pearuser, waiting)
    }
}

// A shell block's stdout is the new value; a nonzero exit stops the line, its stderr the
// problem. A shell gate passes on exit 0; any other stops the line quietly.
@(private = "file")
waiting_finish :: proc(pearuser: ^Pearuser, waiting: ^Waiting) {
    run := waiting.shell
    defer step_run_free(run)
    listings_refresh(pearuser)
    if lock, locked := run.archive_locked.?; locked && !popup_up(pearuser) {
        waiting.shell = nil
        password_ask(pearuser, lock.archive, lock.problem, Step_Retry{waiting})
        return
    }
    defer waiting_free(waiting)
    if run.problem != nil {
        say(pearuser, fmt.tprintf("sh does not start: %s", os.error_string(run.problem)))
        return
    }
    _, is_gate := waiting.line.steps[waiting.step].(Gate)
    value := waiting.value
    switch {
    case is_gate && run.exit_code != 0:
        return
    case run.exit_code != 0:
        errors := strings.trim_space(string(run.errors))
        say(pearuser, errors != "" ? errors : fmt.tprintf("%s exited %d", run.text, run.exit_code))
        return
    case !is_gate:
        value = strings.clone(string(run.output), context.temp_allocator)
    }
    if from, goes_on := waiting.after.(Steps_From); goes_on {
        line_continue(pearuser, waiting.line, int(from), value)
    }
}

waiting_free :: proc(waiting: ^Waiting) {
    virtual.arena_destroy(&waiting.arena)
    free(waiting)
}

line_continue :: proc(pearuser: ^Pearuser, line: Line, first: int, value: string) {
    value := value
    problem: string
    ok := true
    for index in first ..< len(line.steps) {
        switch step in line.steps[index] {
        case Block:
            if string(step) == PICK_BLOCK {
                picker_open_lines(pearuser, value, line, index + 1)
                return
            }
            if operation, is_operation := file_operation_find(pearuser, string(step)); is_operation {
                file_operation_start(pearuser, line, index, value, string(step), operation)
                return
            }
            if work, off_frame := step_work(pearuser, string(step)); off_frame {
                line_wait(pearuser, line, index, Steps_From(index + 1), value, string(step), work)
                return
            }
            value, problem, ok = block_run(pearuser, value, string(step))
        case Gate:
            if work, off_frame := step_work(pearuser, string(step)); off_frame {
                line_wait(pearuser, line, index, Steps_From(index + 1), value, string(step), work)
                return
            }
            passed: bool
            passed, problem, ok = gate_run(pearuser, value, string(step))
            if ok && !passed {
                return
            }
        case Place_Name:
            problem, ok = place_write(pearuser, string(step), value)
        }
        if !ok {
            say(pearuser, problem)
            return
        }
    }
    if problem, ok = place_write(pearuser, string(line.sink), value); !ok {
        say(pearuser, problem)
    }
}

// trash takes the value's paths; copy, move and extract send them into the folder the name after
// them names, and that name is not written.
@(private = "file")
file_operation_start :: proc(pearuser: ^Pearuser, line: Line, index: int, value, step: string, operation: File_Operation) {
    name := FILE_OPERATION_NAMES[operation]
    if operation == .Trash {
        if len(words_split(step)) > 1 {
            say(pearuser, "trash takes no words")
            return
        }
        line_wait(pearuser, line, index, Steps_From(index + 1), value, step, Trash_Work{})
        return
    }
    if len(words_split(step)) > 1 {
        say(pearuser, fmt.tprintf("%s takes no words; its folder is the name after it", name))
        return
    }
    folder_name, after, named := name_after(line, index)
    if !named {
        say(pearuser, fmt.tprintf("%s needs a folder named after it", name))
        return
    }
    folder, problem, ok := named_folder_read(pearuser, folder_name)
    if !ok {
        say(pearuser, problem)
        return
    }
    if operation != .Extract && !os.is_dir(folder) {
        say(pearuser, fmt.tprintf("not a folder: %s", folder))
        return
    }
    work: Work
    #partial switch operation {
    case .Copy:
        work = Copy_Work{strings.clone(folder), passwords_clone(pearuser)}
    case .Move:
        work = Move_Work{strings.clone(folder)}
    case .Extract:
        work = Extract_Work{strings.clone(folder), passwords_clone(pearuser)}
    }
    line_wait(pearuser, line, index, after, value, step, work)
}

// The name after the step at index: a name between steps, or the sink after the last step.
@(private = "file")
name_after :: proc(line: Line, index: int) -> (name: string, after: After, found: bool) {
    if index == len(line.steps) - 1 {
        return string(line.sink), Line_End{}, true
    }
    if next, is_name := line.steps[index + 1].(Place_Name); is_name {
        return string(next), Steps_From(index + 2), true
    }
    return
}

// A place's value when name is a place, else name as a line's path. Temp-allocated.
@(private = "file")
named_folder_read :: proc(pearuser: ^Pearuser, name: string) -> (folder, problem: string, ok: bool) {
    if source, is_place := source_find(name); is_place {
        value: string
        value, problem, ok = source.read(pearuser)
        return path_read(value), problem, ok
    }
    return line_path_resolve(pearuser, name)
}

// Starts the step's work; the line goes on once it ends.
@(private = "file")
line_wait :: proc(pearuser: ^Pearuser, line: Line, step: int, after: After, value, text: string, work: Work) {
    waiting := new(Waiting)
    allocator := virtual.arena_allocator(&waiting.arena)
    waiting.line = line_clone(line, allocator)
    waiting.step = step
    waiting.after = after
    waiting.value = strings.clone(value, allocator)
    waiting.shell = new_clone(Step_Run{work = work, text = strings.clone(text), input = strings.clone(value), folder = strings.clone(pearuser.workspace)})
    step_run_start(waiting.shell)
    append(&pearuser.waiting, waiting)
}

line_clone :: proc(line: Line, allocator: runtime.Allocator) -> Line {
    context.allocator = allocator
    cloned := Line{sink = Place_Name(strings.clone(string(line.sink)))}
    switch source in line.source {
    case Place_Name:
        cloned.source = Place_Name(strings.clone(string(source)))
    case Literal:
        cloned.source = Literal(strings.clone(string(source)))
    case Pick:
        cloned.source = source
    }
    cloned.steps = make([dynamic]Step, 0, len(line.steps))
    for step in line.steps {
        switch step in step {
        case Block:
            append(&cloned.steps, Block(strings.clone(string(step))))
        case Gate:
            append(&cloned.steps, Gate(strings.clone(string(step))))
        case Place_Name:
            append(&cloned.steps, Place_Name(strings.clone(string(step))))
        }
    }
    return cloned
}

// The file operation a block names, unless a pearline function has the name.
@(private = "file")
file_operation_find :: proc(pearuser: ^Pearuser, step: string) -> (operation: File_Operation, found: bool) {
    words := words_split(step)
    if len(words) == 0 || lua_function_find(pearuser.lua, words[0]) {
        return
    }
    for name, each in FILE_OPERATION_NAMES {
        if name == words[0] {
            return each, true
        }
    }
    return
}

// What runs off the frame: sh -c, unless a number block or a pearline function. Its text is the
// caller's to own.
@(private = "file")
step_work :: proc(pearuser: ^Pearuser, step: string) -> (work: Work, off_frame: bool) {
    if _, is_number := number_block_read(step); is_number {
        return
    }
    words := words_split(step)
    if len(words) == 0 || lua_function_find(pearuser.lua, words[0]) {
        return
    }
    return Shell_Work(strings.clone(step)), true
}

// A signed number: |+1|, |-1|.
@(private = "file")
number_block_read :: proc(step: string) -> (added: int, ok: bool) {
    if !strings.has_prefix(step, "+") && !strings.has_prefix(step, "-") {
        return
    }
    return strconv.parse_int(step)
}

// A number block adds itself to the value; else the first word names a pearline function.
// Temp-allocated.
@(private = "file")
block_run :: proc(pearuser: ^Pearuser, value, step: string) -> (result, problem: string, ok: bool) {
    if added, is_number := number_block_read(step); is_number {
        number, value_is_number := strconv.parse_int(strings.trim_space(value))
        if !value_is_number {
            return "", fmt.tprintf("%s adds to a number, not %q", step, value), false
        }
        return fmt.tprint(number + added), "", true
    }
    words := words_split(step)
    if len(words) == 0 {
        return "", "a block is empty", false
    }
    return lua_call_block(pearuser.lua, words, value)
}

// A pearline function's; a gate passes the value on unchanged, and a false one stops the line.
@(private = "file")
gate_run :: proc(pearuser: ^Pearuser, value, step: string) -> (passed: bool, problem: string, ok: bool) {
    words := words_split(step)
    if len(words) == 0 {
        return false, "a gate is empty", false
    }
    return lua_call_gate(pearuser.lua, words, value)
}

// A step's words as sh splits them, quotes taken off. Temp-allocated.
@(private = "file")
words_split :: proc(text: string) -> []string {
    words := make([dynamic]string, context.temp_allocator)
    word := strings.builder_make(context.temp_allocator)
    in_word := false
    quote := Quote.Outside
    for index := 0; index < len(text); {
        character, kind, next := shell_byte_read(text, index, &quote)
        index = next
        switch {
        case kind == .Bare && (character == ' ' || character == '\t'):
            if in_word {
                append(&words, strings.clone(strings.to_string(word), context.temp_allocator))
                strings.builder_reset(&word)
            }
            in_word = false
        case kind == .Mark:
            in_word = true  // '' is an empty word
        case:
            strings.write_byte(&word, character)
            in_word = true
        }
    }
    if in_word {
        append(&words, strings.to_string(word))
    }
    return words[:]
}

// The quoted text after the quote text starts with, and where its closing quote ends.
@(private = "file")
literal_read :: proc(text: string) -> (literal: Literal, end: int, closed: bool) {
    built := strings.builder_make()
    quote := Quote.Outside
    _, _, end = shell_byte_read(text, 0, &quote)
    for end < len(text) {
        character, kind, next := shell_byte_read(text, end, &quote)
        end = next
        if kind == .Mark {
            return Literal(strings.to_string(built)), end, true
        }
        strings.write_byte(&built, character)
    }
    return
}

@(private = "file")
space_skip :: proc(text: string, position: int) -> int {
    position := position
    for position < len(text) && (text[position] == ' ' || text[position] == '\t') {
        position += 1
    }
    return position
}

@(private = "file")
word_end_find :: proc(text: string, position: int) -> int {
    position := position
    for position < len(text) && !strings.contains_rune(" \t|?", rune(text[position])) {
        position += 1
    }
    return position
}

// The first closer outside shell quotes and backslashes.
@(private = "file")
step_end_find :: proc(text: string, position: int, closer: u8) -> (end: int, closed: bool) {
    quote := Quote.Outside
    for end = position; end < len(text); {
        character, kind, next := shell_byte_read(text, end, &quote)
        if kind == .Bare && character == closer {
            return end, true
        }
        end = next
    }
    return end, false
}

@(private = "file")
Quote :: enum {
    Outside,
    Single,
    Double,
}

@(private = "file")
Shell_Byte :: enum {
    Bare,  // outside quotes, not escaped: it may close a step or end a word
    Literal,  // quoted or escaped: text
    Mark,  // a quote that opens or closes: taken off
}

// The byte at index as sh reads it, and where the next one starts. '' keeps its text as is;
// elsewhere a backslash makes the byte after it Literal.
@(private = "file")
shell_byte_read :: proc(text: string, index: int, quote: ^Quote) -> (character: u8, kind: Shell_Byte, next: int) {
    character = text[index]
    switch {
    case quote^ == .Single && character == '\'', quote^ == .Double && character == '"':
        quote^ = .Outside
        return character, .Mark, index + 1
    case quote^ != .Single && character == '\\' && index + 1 < len(text):
        return text[index + 1], .Literal, index + 2
    case quote^ != .Outside:
        return character, .Literal, index + 1
    case character == '\'':
        quote^ = .Single
        return character, .Mark, index + 1
    case character == '"':
        quote^ = .Double
        return character, .Mark, index + 1
    }
    return character, .Bare, index + 1
}
