// kippsrv's facts, for the homes that show the desktop's state: notif, tray and weather.
package figer

import "core:fmt"
import "core:os"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"

KIPPSRV_PATTERNS :: [?]string{"notif/*", "tray/*", "weather/*"}

kippsrv: kipp.Facts

kippsrv_start :: proc() {
    path := fmt.tprintf("%s/kippsrv.sock", os.get_env("XDG_RUNTIME_DIR", context.temp_allocator))
    patterns := KIPPSRV_PATTERNS
    kipp.facts_open(&kippsrv, path, "figer", patterns[:])
    ui.reader_start(&kippsrv, kipp.facts_wait)
}

// From the tick: what came since the last.
kippsrv_take :: proc() {
    kipp.facts_take(&kippsrv)
}

kippsrv_publish :: proc(topic: string, fields: ..string) -> bool {
    return kipp.facts_publish(&kippsrv, topic, ..fields)
}
