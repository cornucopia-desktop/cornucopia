package listing

// Copy, move and trash as jobs off the frame loop, from oter's fsop; sel says what they act on.
// (hole file-operations :tags pearuser :sev gap :needs (lua-functions)) no file can be copied, moved or trashed; whether these are Odin procs given to Lua is open (ws.md).
operations_start :: proc(sources: []string, destination: string) {
}
