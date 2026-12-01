// libkipp's facts as an app runs them: a reader thread in facts_wait, the tick taking and publishing
// probe/ping every 50 ms for 5 seconds. Usage: helper <socket>.
package main

import "core:os"
import "core:thread"
import "core:time"
import kipp "libs:libkipp/src"

main :: proc() {
    facts: kipp.Facts
    patterns := [?]string{"probe/*"}
    kipp.facts_open(&facts, os.args[1], "probe", patterns[:])
    thread.create_and_start_with_poly_data(&facts, proc(facts: ^kipp.Facts) {
        for kipp.facts_wait(facts) {
            free_all(context.temp_allocator)
        }
    })
    for _ in 0 ..< 100 {
        kipp.facts_take(&facts)
        kipp.facts_publish(&facts, "probe/ping", "n=1")
        free_all(context.temp_allocator)
        time.sleep(50 * time.Millisecond)
    }
}
