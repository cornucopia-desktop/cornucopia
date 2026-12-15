// A kipp 2 client: one socket, whole lines in and out. The framing is vendor/kipp/SPEC.md.
package kipp

import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"

// One line, newline included.
LINE_LIMIT :: 1024
BACKOFF_FIRST :: 100 * time.Millisecond
BACKOFF_LAST :: 2 * time.Second

// The will, the held values and the subscriptions are sent again on each connect, so a broker
// restart loses nothing.
Client :: struct {
    path:          string,
    name:          string,
    will:          string, // a retain or publish line; empty for none
    held:          [dynamic]string, // retain lines
    subscriptions: [dynamic]string,
    socket:        posix.FD, // -1 while disconnected
    received:      [dynamic]u8, // a partial line, until its newline arrives
    backoff:       time.Duration,
    attempted:     time.Time,
}

// The verb, the topic, and the key=value fields after it.
Message :: struct {
    verb:    string,
    topic:   string,
    payload: string,
}

// (hole kipp-client-fixed :tags memory :sev polish) path and name cloned and never freed, will cloned per set, received grows by append; an address filled once, [LINE_LIMIT]u8 name and will, a [2 * LINE_LIMIT]u8 receive buffer.
client_make :: proc(path, name: string) -> Client {
    return {path = strings.clone(path), name = strings.clone(name), socket = -1, backoff = BACKOFF_FIRST}
}

connect :: proc(client: ^Client) -> bool {
    client.attempted = time.now()
    address := posix.sockaddr_un {
        sun_family = .UNIX,
    }
    copy(address.sun_path[:len(address.sun_path) - 1], client.path)
    socket := posix.socket(.UNIX, .STREAM)
    if socket < 0 {
        client.backoff = min(client.backoff * 2, BACKOFF_LAST)
        return false
    }
    posix.fcntl(socket, .SETFD, posix.FD_CLOEXEC)
    if posix.connect(socket, (^posix.sockaddr)(&address), size_of(address)) != .OK {
        posix.close(socket)
        client.backoff = min(client.backoff * 2, BACKOFF_LAST)
        return false
    }
    client.socket = socket
    client.backoff = BACKOFF_FIRST
    written := write_line(client, strings.concatenate({"connect\t", client.name}, context.temp_allocator))
    if client.will != "" {
        written &&= write_line(client, strings.concatenate({"will\t", client.will}, context.temp_allocator))
    }
    for line in client.held {
        written &&= write_line(client, line)
    }
    for pattern in client.subscriptions {
        written &&= write_line(client, strings.concatenate({"subscribe\t", pattern}, context.temp_allocator))
    }
    return written
}

// Connects again once the backoff has passed. Call it each time round the loop.
// True when it just connected: retain your values again then.
retry :: proc(client: ^Client) -> bool {
    return client.socket < 0 && time.since(client.attempted) >= client.backoff && connect(client)
}

// How long poll may sleep: until the next retry, or for good while connected.
poll_timeout :: proc(client: ^Client) -> i32 {
    return client.socket < 0 ? i32(time.duration_milliseconds(client.backoff)) : -1
}

// A value; it needs a field. False when disconnected or the line is refused.
retain :: proc(client: ^Client, topic: string, fields: ..string) -> bool {
    line, made := retain_make(topic, ..fields)
    return made && write_line(client, line)
}

// A value for the life of the client: retained now and on each connect. False when disconnected
// or the line is refused; a refused line is not held.
hold :: proc(client: ^Client, topic: string, fields: ..string) -> bool {
    line := retain_make(topic, ..fields) or_return
    append(&client.held, strings.clone(line))
    return write_line(client, line)
}

// The topic's value is gone. False when disconnected or the line is refused.
delete_topic :: proc(client: ^Client, topic: string) -> bool {
    line, made := line_make("delete", topic)
    return made && write_line(client, line)
}

// An event; the broker keeps nothing.
publish :: proc(client: ^Client, topic: string, fields: ..string) -> bool {
    line, made := line_make("publish", topic, ..fields)
    return made && write_line(client, line)
}

subscribe :: proc(client: ^Client, pattern: string) -> bool {
    if !slice.contains(client.subscriptions[:], pattern) {
        append(&client.subscriptions, strings.clone(pattern))
    }
    return write_line(client, strings.concatenate({"subscribe\t", pattern}, context.temp_allocator))
}

unsubscribe :: proc(client: ^Client, pattern: string) -> bool {
    for held, index in client.subscriptions {
        if held == pattern {
            delete(held)
            ordered_remove(&client.subscriptions, index)
            break
        }
    }
    return write_line(client, strings.concatenate({"unsubscribe\t", pattern}, context.temp_allocator))
}

// The line the broker acts on when this connection ends: `retain\tstatus/bar\tstate=offline`.
// (hole kipp-client-fixed) delete and clone per set; dialog.odin leaks the aprintf it passes.
will_set :: proc(client: ^Client, line: string) -> bool {
    delete(client.will)
    client.will = strings.clone(line)
    return write_line(client, strings.concatenate({"will\t", line}, context.temp_allocator))
}

// Reads what the socket holds. False when the connection is gone; disconnect then.
receive :: proc(client: ^Client) -> bool {
    chunk: [4096]u8
    count := posix.read(client.socket, &chunk[0], len(chunk))
    if count <= 0 {
        return false
    }
    append(&client.received, ..chunk[:count])
    return true
}

// The next whole line received, without its newline, in the temp allocator.
line_next :: proc(client: ^Client) -> (line: string, found: bool) {
    end := strings.index_byte(string(client.received[:]), '\n')
    if end < 0 {
        return "", false
    }
    line = strings.clone(string(client.received[:end]), context.temp_allocator)
    remove_range(&client.received, 0, end + 1)
    return line, true
}

disconnect :: proc(client: ^Client) {
    posix.close(client.socket)
    client.socket = -1
    clear(&client.received)
}

parse :: proc(line: string) -> (message: Message) {
    rest: string
    message.verb, _, rest = strings.partition(line, "\t")
    message.topic, _, message.payload = strings.partition(rest, "\t")
    return
}

value :: proc(payload, key: string) -> string {
    rest := payload
    for field in strings.split_iterator(&rest, "\t") {
        name, equals, found := strings.partition(field, "=")
        if equals != "" && name == key {
            return found
        }
    }
    return ""
}

@(private)
retain_make :: proc(topic: string, fields: ..string) -> (line: string, made: bool) {
    if len(fields) == 0 {
        return "", false
    }
    return line_make("retain", topic, ..fields)
}

// Joins verb, topic and key=value fields, with control characters dropped from each field.
// Refuses a field with no `=` and a line over the limit.
@(private)
line_make :: proc(verb, topic: string, fields: ..string) -> (line: string, made: bool) {
    builder := strings.builder_make(context.temp_allocator)
    strings.write_string(&builder, verb)
    strings.write_byte(&builder, '\t')
    strings.write_string(&builder, topic)
    for field in fields {
        if strings.index_byte(field, '=') < 0 {
            return "", false
        }
        strings.write_byte(&builder, '\t')
        for character in transmute([]u8)field {
            if character >= 0x20 && character != 0x7f {
                strings.write_byte(&builder, character)
            }
        }
    }
    line = strings.to_string(builder)
    return line, len(line) + 1 <= LINE_LIMIT
}

// A short write means the broker has stopped reading, so the connection goes.
@(private)
write_line :: proc(client: ^Client, line: string) -> bool {
    if client.socket < 0 || len(line) + 1 > LINE_LIMIT {
        return false
    }
    if !send_line(client, line) {
        disconnect(client)
        return false
    }
    return true
}

// False on a short send, which leaves the stream torn mid-line.
@(private)
send_line :: proc(client: ^Client, line: string) -> bool {
    text := strings.concatenate({line, "\n"}, context.temp_allocator)
    return posix.send(client.socket, raw_data(text), len(text), {.NOSIGNAL}) == len(text)
}
