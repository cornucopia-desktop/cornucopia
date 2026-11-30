// Binding for base16.h.
package base16

foreign import library "../build/libbase16.a"

@(default_calling_convention = "c", link_prefix = "base16_")
foreign library {
    // Fills colors with 0xRRGGBBAA, base00 to base0F, and returns true; false leaves them as they were.
    read :: proc(path: cstring, colors: ^[16]u32) -> bool ---
    read_text :: proc(text: cstring, colors: ^[16]u32) -> bool ---
}
