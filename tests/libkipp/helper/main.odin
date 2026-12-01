// libkipp as an app uses it. Retains status/probe and probe/held on each connect, holds probe/kept,
// deletes probe/held on probe/drop, prints each message it gets as `verb topic v`. Usage: helper <socket>.
package main

import "core:fmt"
import "core:os"
import "core:sys/posix"
import kipp "libs:libkipp/src"

main :: proc() {
    client := kipp.client_make(os.args[1], "probe")
    kipp.will_set(&client, "retain\tstatus/probe\tstate=offline")
    kipp.subscribe(&client, "probe/*")
    kipp.hold(&client, "probe/kept", "v=1")
    for {
        if kipp.retry(&client) {
            kipp.retain(&client, "status/probe", "state=online")
            kipp.retain(&client, "probe/held", "v=1")
        }
        descriptor := posix.pollfd{fd = client.socket, events = {.IN}}
        if client.socket < 0 {
            posix.poll(nil, 0, kipp.poll_timeout(&client))
            continue
        }
        if posix.poll(&descriptor, 1, -1) <= 0 {
            continue
        }
        if !kipp.receive(&client) {
            kipp.disconnect(&client)
            continue
        }
        for line in kipp.line_next(&client) {
            message := kipp.parse(line)
            if message.verb == "publish" && message.topic == "probe/drop" {
                kipp.delete_topic(&client, "probe/held")
            }
            fmt.printf("%s %s %s\n", message.verb, message.topic, kipp.value(message.payload, "v"))
        }
        os.flush(os.stdout)
        free_all(context.temp_allocator)
    }
}
