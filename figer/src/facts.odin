// kippsrv's facts, for the homes that show the desktop's state: cal, notif, tray and weather.
package figer

facts: map[string]string  // topic -> payload, as kippsrv retains them

// (hole figer-facts :tags (figer pre-release) :sev gap) figer reads no kippsrv, so facts stays empty and requests go nowhere; currant/src/bar/source.odin moves into libkipp, and the bar and figer both take it, on $XDG_RUNTIME_DIR/kippsrv.sock.
facts_request :: proc(topic: string, fields: ..string) {
}
