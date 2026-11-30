// Binding for ../sc2_fields.h. The struct stays opaque; tests/sc2_layout checks the constants.
package sc2_fields

foreign import library "../build/libsc2fields.a"

FIELDS_CAPACITY :: 4194304
INBOX_CAPACITY :: 16777216

FIELDS_MAGIC :: 0x66326373
FIELDS_VERSION :: 1

INBOX_SENT :: 0
INBOX_BUSY :: 1
INBOX_TOO_BIG :: 2

Fields :: struct {}

@(default_calling_convention = "c", link_prefix = "sc2_")
foreign library {
    fields_open :: proc(wake: proc "c" ()) -> ^Fields ---
    fields_set :: proc(fields: ^Fields, name: cstring, value: cstring) -> i32 ---
    inbox_take :: proc(fields: ^Fields, length: ^u32) -> [^]u8 ---
    fields_attach :: proc(pid: i32) -> ^Fields ---
    fields_get :: proc(fields: ^Fields, name: cstring) -> cstring ---
    inbox_put :: proc(fields: ^Fields, line: cstring, feed: [^]u8, feed_length: u32) -> i32 ---
    fields_detach :: proc(fields: ^Fields) ---
}
