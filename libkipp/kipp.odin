// A kipp client: one socket, whole lines in and out. The framing is vendor/kipp/SPEC.md.
package kipp

import "core:strings"
import "core:sys/posix"
import "core:time"

// One line, newline included.
LINE_LIMIT :: 1024
BACKOFF_FIRST :: 100 * time.Millisecond
BACKOFF_LAST :: 2 * time.Second

Client :: struct {
    path:      string,
    socket:    posix.FD, // -1 while disconnected
    received:  [dynamic]u8, // a partial line, until its newline arrives
    backoff:   time.Duration,
    attempted: time.Time,
}

// The kind, the subject fields up to the first field holding `=`, then the attributes.
Message :: struct {
    kind:       string,
    subject:    string,
    attributes: string,
}

client_make :: proc(path: string) -> Client {
    return {path = strings.clone(path), socket = -1, backoff = BACKOFF_FIRST}
}

connect :: proc(client: ^Client) -> bool {
    client.attempted = time.now()
    address := posix.sockaddr_un {
        sun_family = .UNIX,
    }
    copy(address.sun_path[:len(address.sun_path) - 1], client.path)
    socket := posix.socket(.UNIX, .STREAM)
    if socket >= 0 {
        posix.fcntl(socket, .SETFD, posix.FD_CLOEXEC)
        if posix.connect(socket, (^posix.sockaddr)(&address), size_of(address)) == .OK {
            client.socket = socket
            client.backoff = BACKOFF_FIRST
            return true
        }
        posix.close(socket)
    }
    client.backoff = min(client.backoff * 2, BACKOFF_LAST)
    return false
}

// Connects again once the backoff has passed. Call it each time round the loop.
retry :: proc(client: ^Client) {
    if client.socket < 0 && time.since(client.attempted) >= client.backoff {
        connect(client)
    }
}

// How long poll may sleep: until the next retry, or for good while connected.
poll_timeout :: proc(client: ^Client) -> i32 {
    return client.socket < 0 ? i32(time.duration_milliseconds(client.backoff)) : -1
}

// One line, without its newline. False when disconnected or over the limit.
send :: proc(client: ^Client, line: string) -> bool {
    if client.socket < 0 || len(line) + 1 > LINE_LIMIT {
        return false
    }
    text := strings.concatenate({line, "\n"}, context.temp_allocator)
    posix.send(client.socket, raw_data(text), len(text), {.NOSIGNAL})
    return true
}

// Reads what the socket holds. False when the connection is gone, and the client is closed.
receive :: proc(client: ^Client) -> bool {
    chunk: [4096]u8
    count := posix.read(client.socket, &chunk[0], len(chunk))
    if count <= 0 {
        disconnect(client)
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
    message.kind, _, rest = strings.partition(line, "\t")
    subject_end := 0
    for subject_end < len(rest) {
        field, _, _ := strings.partition(rest[subject_end:], "\t")
        if strings.index_byte(field, '=') >= 0 {
            break
        }
        subject_end += len(field) + 1
    }
    subject_end = min(subject_end, len(rest))
    message.subject = strings.trim_suffix(rest[:subject_end], "\t")
    message.attributes = rest[subject_end:]
    return
}

attribute :: proc(message: Message, key: string) -> string {
    rest := message.attributes
    for field in strings.split_iterator(&rest, "\t") {
        name, equals, value := strings.partition(field, "=")
        if equals != "" && name == key {
            return value
        }
    }
    return ""
}
