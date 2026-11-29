// Binding for forms.h.
package forms

foreign import library "../build/libforms.a"

SYMBOL :: 0
TEXT :: 1
LIST :: 2

Value :: struct {
    type:   i32,
    length: u32,  // bytes of a symbol or text, items of a list
    text:   cstring,
    items:  [^]Value,
    line:   i32,  // where it starts in its file; 0 for one made, not read
}

File :: struct {}

@(default_calling_convention = "c", link_prefix = "forms_")
foreign library {
    read :: proc(path: cstring) -> ^File ---
    read_text :: proc(name: cstring, text: cstring) -> ^File ---
    read_text_at :: proc(name: cstring, text: cstring, line: i32) -> ^File ---
    all :: proc(file: ^File) -> ^Value ---
    kind :: proc(form: ^Value) -> cstring ---
    field :: proc(file: ^File, form: ^Value, key: cstring) -> ^Value ---
    field_text :: proc(file: ^File, form: ^Value, key: cstring) -> cstring ---
    find :: proc(file: ^File, key: cstring) -> ^Value ---
    find_text :: proc(file: ^File, key: cstring) -> cstring ---
    problem :: proc(file: ^File) -> cstring ---
    source :: proc(file: ^File, index: u32) -> cstring ---
    decimal :: proc(value: ^Value, number: ^f64) -> bool ---
    integer :: proc(value: ^Value, low, high: i64, number: ^i64) -> bool ---
    integer_clamped :: proc(value: ^Value, low, high: i64, number: ^i64) -> bool ---
    path :: proc(path: cstring, expanded: [^]u8, size: uint) -> bool ---
    close :: proc(file: ^File) ---
}

// A list's items; empty for a symbol or text.
items :: proc(value: ^Value) -> []Value {
    return value.type == LIST ? value.items[:value.length] : nil
}
