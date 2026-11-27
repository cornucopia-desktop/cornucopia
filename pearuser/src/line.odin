// Lines shaped like eloq's: a source, |blocks| and ?gates?, a sink.
package pearuser

Step_Kind :: enum {
    Block,
    Gate,
}

Step :: struct {
    kind: Step_Kind,
    text: string,  // the closing | or ? is the first one outside shell quotes
}

Line :: struct {
    source, sink: string,
    steps:        [dynamic]Step,
}

// (hole line-parse :tags pearuser :sev gap) no line parses.
line_parse :: proc(text: string) -> (line: Line, ok: bool) {
    return {}, false
}

// A step's first word names a Lua function, else the step runs with sh -c. A shell step is a
// child off the frame loop; the line waits on it.
// (hole line-run :tags pearuser :sev gap :needs (line-parse line-ends lua-functions)) no line runs.
line_run :: proc(pearuser: ^Pearuser, line: ^Line) {
}

// sel, src, clip, status, tab: names and which view reads or writes each are open (ws.md).
// (hole line-ends :tags pearuser :sev gap) no source gives a value and no sink takes one.
source_read :: proc(pearuser: ^Pearuser, name: string) -> (value: []u8, ok: bool) {
    return nil, false
}

sink_write :: proc(pearuser: ^Pearuser, name: string, value: []u8) -> (ok: bool) {
    return false
}
