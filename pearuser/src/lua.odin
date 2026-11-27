// The user's Lua functions: blocks and gates. Odin ships Lua 5.4 as vendor:lua/5.4.
package pearuser

// (hole lua-functions :tags pearuser :sev gap) no Lua state; no function files are loaded, so every step goes to the shell.
lua_function_find :: proc(pearuser: ^Pearuser, name: string) -> (found: bool) {
    return false
}

// A gate must return a boolean and a block a string; anything else is an error.
lua_call_block :: proc(pearuser: ^Pearuser, name, arguments: string, value: []u8) -> (output: []u8, ok: bool) {
    return nil, false
}

lua_call_gate :: proc(pearuser: ^Pearuser, name, arguments: string, value: []u8) -> (passed: bool, ok: bool) {
    return false, false
}

// What a function can reach in the app: cursor, selection, tabs, the workspace. Open (ws.md).
// (hole lua-app-table :tags pearuser :sev gap :needs (lua-functions)) functions see only their value and arguments; no app table, no watchdog.
lua_app_table_push :: proc(pearuser: ^Pearuser) {
}
