// Both sides of the fields, for the tests. app [name]: an app idle on its own input eventfd, as
// under a host, with dir /tmp/<name>; the inbox watcher wakes it there.
// get, put, watch: plumer's reads and writes against a pid.
package helper

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"
import fields "figlibs:libsc2fields/src"

main :: proc() {
    if len(os.args) < 2 {
        os.exit(2)
    }
    switch os.args[1] {
    case "app":
        app()
    case "get":
        get()
    case "put":
        put()
    case "watch":
        watch()
    }
    os.exit(2)
}

// The app's own input eventfd, as a host would write it.
input_event: posix.FD

wake :: proc "c" () {
    one := u64(1)
    posix.write(input_event, ([^]u8)(&one), size_of(one))
}

app :: proc() {
    descriptor, _ := linux.eventfd(0, {})
    input_event = posix.FD(descriptor)
    shared := fields.fields_open(wake)
    name := len(os.args) > 2 ? os.args[2] : "somewhere"
    fields.fields_set(shared, "sel", "one\ntwo words")
    fields.fields_set(shared, "dir", strings.clone_to_cstring(fmt.tprintf("/tmp/%s", name)))
    fields.fields_set(shared, "gone", "soon")
    fields.fields_set(shared, "gone", nil)
    fmt.println("ready", posix.getpid())
    os.flush(os.stdout)
    for {
        waiting := posix.pollfd{fd = input_event, events = {.IN}}
        posix.poll(&waiting, 1, -1)
        count: [8]u8
        posix.read(input_event, &count[0], len(count))
        length: u32
        taken := fields.inbox_take(shared, &length)
        if taken == nil {
            continue
        }
        line, _, feed := strings.partition(string(taken[:length]), "\x00")
        if line == "churn" {
            churn(shared)
        }
        fields.fields_set(shared, "got", strings.clone_to_cstring(line, context.temp_allocator))
        fields.fields_set(shared, "feed", strings.clone_to_cstring(feed, context.temp_allocator))
        free_all(context.temp_allocator)
    }
}

// Flips one field between two lengths, so a reader without the sequence rule sees a torn value.
churn :: proc(shared: ^fields.Fields) {
    short := strings.repeat("a", 1000, context.temp_allocator)
    long := strings.repeat("b", 3000, context.temp_allocator)
    short_text := strings.clone_to_cstring(short, context.temp_allocator)
    long_text := strings.clone_to_cstring(long, context.temp_allocator)
    start := time.now()
    for index := 0; time.since(start) < 2 * time.Second; index += 1 {
        fields.fields_set(shared, "churn", index % 2 == 0 ? short_text : long_text)
    }
}

attach :: proc() -> ^fields.Fields {
    pid, _ := strconv.parse_int(os.args[2])
    shared := fields.fields_attach(i32(pid))
    if shared == nil {
        fmt.println("no fields")
        os.exit(1)
    }
    return shared
}

get :: proc() {
    shared := attach()
    value := fields.fields_get(shared, strings.clone_to_cstring(os.args[3]))
    if value == nil {
        fmt.println("missing")
        os.exit(1)
    }
    fmt.print(value)
    os.exit(0)
}

put :: proc() {
    shared := attach()
    feed, _ := os.read_entire_file(os.stdin, context.allocator)
    result := fields.inbox_put(shared, strings.clone_to_cstring(os.args[3]), raw_data(feed), u32(len(feed)))
    results := [?]string{"sent", "busy", "too big"}
    fmt.println(results[result])
    os.exit(0)
}

// Reads one field many times; prints how many reads were neither whole value.
watch :: proc() {
    shared := attach()
    torn := 0
    for _ in 0 ..< 200000 {
        value := string(fields.fields_get(shared, "churn"))
        whole := (len(value) == 1000 && strings.count(value, "a") == 1000) || (len(value) == 3000 && strings.count(value, "b") == 3000)
        torn += whole ? 0 : 1
    }
    fmt.println("torn", torn)
    os.exit(0)
}
