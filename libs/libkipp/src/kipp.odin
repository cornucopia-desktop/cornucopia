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
    address:         posix.sockaddr_un,
    name:            [LINE_LIMIT]u8,
    name_length:     int,
    will:            [LINE_LIMIT]u8, // a retain, delete or publish line
    will_length:     int, // 0 for none
    held:            [dynamic]string, // retain lines
    subscriptions:   [dynamic]string,
    socket:          posix.FD, // -1 while disconnected
    received:        [2 * LINE_LIMIT]u8, // whole lines and a partial one, until its newline arrives
    received_length: int,
    backoff:         time.Duration,
    attempted:       time.Time,
}

// The verb, the topic, and the key=value fields after it.
Message :: struct {
    verb:    string,
    topic:   string,
    payload: string,
}

client_make :: proc(path, name: string) -> (client: Client) {
    client.address.sun_family = .UNIX
    copy(client.address.sun_path[:len(client.address.sun_path) - 1], path)
    client.name_length = copy(client.name[:], name)
    client.socket = -1
    client.backoff = BACKOFF_FIRST
    return
}

connect :: proc(client: ^Client) -> bool {
    client.attempted = time.now()
    socket := posix.socket(.UNIX, .STREAM)
    if socket < 0 {
        client.backoff = min(client.backoff * 2, BACKOFF_LAST)
        return false
    }
    posix.fcntl(socket, .SETFD, posix.FD_CLOEXEC)
    if posix.connect(socket, (^posix.sockaddr)(&client.address), size_of(client.address)) != .OK {
        posix.close(socket)
        client.backoff = min(client.backoff * 2, BACKOFF_LAST)
        return false
    }
    client.socket = socket
    client.backoff = BACKOFF_FIRST
    name := string(client.name[:client.name_length])
    written := write_line(client, strings.concatenate({"connect\t", name}, context.temp_allocator))
    if client.will_length > 0 {
        will := string(client.will[:client.will_length])
        written &&= write_line(client, strings.concatenate({"will\t", will}, context.temp_allocator))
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
// Kept and sent again on each connect; false while disconnected.
will_set :: proc(client: ^Client, line: string) -> bool {
    client.will_length = copy(client.will[:], line)
    return write_line(client, strings.concatenate({"will\t", line}, context.temp_allocator))
}

// Reads what the socket holds. False when the connection is gone; disconnect then.
// Take every line_next first. A line too long for the buffer fills it, the read gets 0, and the
// connection ends.
receive :: proc(client: ^Client) -> bool {
    free := client.received[client.received_length:]
    count := posix.read(client.socket, raw_data(free), len(free))
    if count <= 0 {
        return false
    }
    client.received_length += count
    return true
}

// The next whole line received, without its newline, in the temp allocator.
line_next :: proc(client: ^Client) -> (line: string, found: bool) {
    received := string(client.received[:client.received_length])
    end := strings.index_byte(received, '\n')
    if end < 0 {
        return "", false
    }
    line = strings.clone(received[:end], context.temp_allocator)
    client.received_length = copy(client.received[:], received[end + 1:])
    return line, true
}

disconnect :: proc(client: ^Client) {
    posix.close(client.socket)
    client.socket = -1
    client.received_length = 0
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
