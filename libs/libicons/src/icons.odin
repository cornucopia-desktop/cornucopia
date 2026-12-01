// Binding for icons.h.
package icons

foreign import library "../build/libicons.a"

STACK_SHOWN :: 3
STACK_SIZE_MINIMUM :: 16
STACK_SIZE_MAXIMUM :: 1024

Image :: struct {
    width, height: i32,
    pixels:        [^]u32,  // R, G, B, A bytes, unpremultiplied, as sc2's pixels
}

@(default_calling_convention = "c", link_prefix = "icons_")
foreign library {
    theme :: proc(name: cstring) ---
    by_name :: proc(name: cstring, size: i32, image: ^Image) -> bool ---
    by_app :: proc(app_id: cstring, size: i32, image: ^Image) -> bool ---
    by_path :: proc(path: cstring, size: i32, image: ^Image) -> bool ---
    thumbnail :: proc(path: cstring, size: i32, image: ^Image) -> bool ---
    by_type :: proc(type: cstring, size: i32, image: ^Image) -> bool ---
    type_of_name :: proc(name: cstring) -> cstring ---
    by_name_in :: proc(folder, name: cstring, size: i32, image: ^Image) -> bool ---
    by_file :: proc(path: cstring, image: ^Image) -> bool ---
    by_memory :: proc(bytes: [^]u8, length: uint, image: ^Image) -> bool ---
    stack :: proc(images: [^]Image, image_count: i32, count: i64, badge, ink: u32, size: i32, stack: ^Image) -> bool ---
    free :: proc(image: ^Image) ---
}
