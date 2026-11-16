package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import fields "../libsc2fields/odin"
import "../vendor/cl"

FIELD_PREFIX :: "$pl_"
ADDRESS_CHARACTERS :: "@#+-*0123456789abcdefghijklmnopqrstuvwxyz"
SHELL_ARGUMENT_LIMIT :: 131072 // the kernel's limit on one argument, and sh -c's command is one

// `<address>$pl_<name>`; the address is `#` when left out.
Reference :: struct {
    start, end: int, // the span in the text, address included
    address:    string,
    name:       string,
}

// A step waiting on oranger's `:where` for each window it reads or sends to, asked one at a time.
Lookup :: struct {
    step:      cl.Step,
    addresses: [dynamic]string, // slices of step.text, which the chain owns
    pids:      [dynamic]i32,
}

lookup: Lookup

reference_find :: proc(text: string, from: int) -> (reference: Reference, found: bool) {
    offset := strings.index(text[from:], FIELD_PREFIX)
    if offset < 0 {
        return {}, false
    }
    prefix := from + offset
    end := prefix + len(FIELD_PREFIX)
    for end < len(text) && (text[end] >= 'a' && text[end] <= 'z' || text[end] == '_') {
        end += 1
    }
    start := prefix
    for start > from && strings.index_byte(ADDRESS_CHARACTERS, text[start - 1]) >= 0 {
        start -= 1
    }
    for start < prefix && text[start] != '@' && text[start] != '#' {
        start += 1
    }
    address := start < prefix ? text[start:prefix] : "#"
    return {start, end, address, text[prefix + len(FIELD_PREFIX):end]}, true
}

// Starts the lookups a step needs; false when it needs none and can run now.
lookup_start :: proc(step: cl.Step) -> bool {
    from := 0
    for {
        reference := reference_find(step.text, from) or_break
        lookup_add(reference.address)
        from = reference.end
    }
    if !step.shell && cl.first_field(step.text) == "send" {
        _, address := cl.first_arg(strings.trim_left_space(step.text[len("send"):]))
        lookup_add(address)
    }
    if len(lookup.addresses) == 0 {
        return false
    }
    lookup.step = step
    lookup_ask()
    return true
}

lookup_waiting :: proc() -> bool {
    return len(lookup.addresses) > 0
}

// oranger's answer to the last `:where`; the step runs once every window has its pid.
lookup_answered :: proc(pid: string) {
    number, _ := strconv.parse_int(pid)
    append(&lookup.pids, i32(number))
    if len(lookup.pids) < len(lookup.addresses) {
        lookup_ask()
        return
    }
    chain.waiting = false
    step_execute(lookup.step)
    lookup_clear()
    pump()
}

lookup_clear :: proc() {
    clear(&lookup.addresses)
    clear(&lookup.pids)
}

@(private = "file")
lookup_add :: proc(address: string) {
    for known in lookup.addresses {
        if known == address {
            return
        }
    }
    append(&lookup.addresses, address)
}

@(private = "file")
lookup_ask :: proc() {
    if problem := manager_send(fmt.tprintf(":where %s", lookup.addresses[len(lookup.pids)])); problem != "" {
        lookup_clear()
        step_failed(problem)
        return
    }
    chain.waiting = true
}

// The fields of the window at address, nil when it has none. The caller detaches.
fields_attach :: proc(address: string) -> ^fields.Fields {
    for known, index in lookup.addresses {
        if known == address {
            return fields.fields_attach(lookup.pids[index])
        }
    }
    return nil
}

field_value :: proc(reference: Reference) -> (value: string, problem: string) {
    shared := fields_attach(reference.address)
    if shared == nil {
        return "", fmt.tprintf("%s has no fields", reference.address)
    }
    defer fields.fields_detach(shared)
    found := fields.fields_get(shared, strings.clone_to_cstring(reference.name, context.temp_allocator))
    if found == nil {
        return "", fmt.tprintf("%s has no %s%s", reference.address, FIELD_PREFIX, reference.name)
    }
    return strings.clone_from_cstring(found, context.temp_allocator), ""
}

// Each field as quoted words, one per line of its value.
expand :: proc(text: string) -> (out: string, problem: string) {
    builder := strings.builder_make(context.temp_allocator)
    from := 0
    for {
        reference := reference_find(text, from) or_break
        strings.write_string(&builder, text[from:reference.start])
        value, missing := field_value(reference)
        if missing != "" {
            return "", missing
        }
        rest := value
        first := true
        for line in strings.split_lines_iterator(&rest) {
            if line == "" {
                continue
            }
            if !first {
                strings.write_byte(&builder, ' ')
            }
            strings.write_string(&builder, cl.sh_arg(line))
            first = false
        }
        from = reference.end
    }
    strings.write_string(&builder, text[from:])
    return strings.to_string(builder), ""
}

// A shell step whose first stage is a field alone: the field is the feed, not words.
field_source :: proc(text: string) -> (reference: Reference, command: string, found: bool) {
    trimmed := strings.trim_left_space(text)
    reference = reference_find(trimmed, 0) or_return
    if reference.start != 0 {
        return {}, "", false
    }
    rest := strings.trim_left_space(trimmed[reference.end:])
    switch {
    case rest == "":
        return reference, "", true
    case strings.has_prefix(rest, "|") && !strings.has_prefix(rest, "||") && !strings.has_prefix(rest, "|&"):
        return reference, rest[1:], true
    }
    return {}, "", false
}

// A shell step, once its windows are known.
shell_run :: proc(step: cl.Step) {
    text := step.text
    feed, fed := cl.piped(&chain, step)
    if reference, command, found := field_source(text); found {
        value, problem := field_value(reference)
        if problem != "" {
            step_failed(problem)
            return
        }
        if command == "" {
            if step.feeds {
                cl.feed_set(&chain, value)
            } else {
                line_say(value)
            }
            cl.done(&chain, true)
            return
        }
        text, feed, fed = command, value, true
    }
    expanded, problem := expand(text)
    if problem == "" && len(expanded) >= SHELL_ARGUMENT_LIMIT {
        problem = "too long for sh once its fields are in; pipe the field instead"
    }
    if problem == "" {
        problem = job_start(expanded, feed, fed, step.feeds)
    }
    if problem != "" {
        step_failed(problem)
        return
    }
    chain.waiting = true
}
