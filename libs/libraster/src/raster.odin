// Binding for raster.h.
package raster

// (hole raster-models-optional :tags (raster bar build) :sev polish) every program links raster-models, so currant needs cargo and cargo-about to build though it never shows a 3D model; a define should leave models out.
// A program with a Rust staticlib of its own takes raster-models into it (pearuser's rust-util-deps)
// and builds with -define:RASTER_MODELS_FROM_APP=true; any other links raster-models' own.
RASTER_MODELS_FROM_APP :: #config(RASTER_MODELS_FROM_APP, false)

when RASTER_MODELS_FROM_APP {
    foreign import library {"../build/libraster.a", "../../libpiece/build/libpiece.a", "../../../vendor/forms/libforms/build/libforms.a"}
} else {
    foreign import library {"../build/libraster.a", "../../libpiece/build/libpiece.a", "../../../vendor/forms/libforms/build/libforms.a", "../models/target/release/libraster_models.a", "system:gcc_s", "system:util", "system:rt"}
}

STACK_SHOWN :: 3
STACK_SIZE_MINIMUM :: 16
STACK_SIZE_MAXIMUM :: 1024
MODEL_SIDE_MAXIMUM :: 4096

Image :: struct {
    width, height: i32,
    pixels:        [^]u32,  // R, G, B, A bytes, unpremultiplied, as sc2's pixels
}

Model :: struct {}
Still :: struct {}

View :: struct {
    azimuth, elevation, scale, center_x, center_y: f32,
}

@(default_calling_convention = "c", link_prefix = "raster_")
foreign library {
    icon_theme :: proc(name: cstring) ---
    icon_by_name :: proc(name: cstring, size: i32, image: ^Image) -> bool ---
    icon_by_app :: proc(app_id: cstring, size: i32, image: ^Image) -> bool ---
    icon_by_path :: proc(path: cstring, size: i32, image: ^Image) -> bool ---
    thumbnail :: proc(path: cstring, size: i32, image: ^Image) -> bool ---
    icon_by_type :: proc(type: cstring, size: i32, image: ^Image) -> bool ---
    type_of_name :: proc(name: cstring) -> cstring ---
    icon_by_name_in :: proc(folder, name: cstring, size: i32, image: ^Image) -> bool ---
    image_by_file :: proc(path: cstring, image: ^Image) -> bool ---
    image_by_memory :: proc(bytes: [^]u8, length: uint, image: ^Image) -> bool ---
    stack :: proc(images: [^]Image, image_count: i32, count: i64, badge, ink: u32, size: i32, stack: ^Image) -> bool ---
    free :: proc(image: ^Image) ---
    model_open :: proc(path: cstring) -> ^Model ---
    model_named :: proc(name: cstring) -> bool ---
    model_close :: proc(model: ^Model) ---
    model_triangle_count :: proc(model: ^Model) -> i64 ---
    model_home :: proc(model: ^Model, width, height: i32) -> View ---
    model_draw_moving :: proc(model: ^Model, view: View, ink: u32, width, height: i32, pixels: [^]u32) -> bool ---
    still_begin :: proc(model: ^Model, view: View, ink: u32, width, height: i32) -> ^Still ---
    still_step :: proc(still: ^Still, triangle_count: i64) -> bool ---
    still_resolve :: proc(still: ^Still, pixels: [^]u32) -> bool ---
    still_end :: proc(still: ^Still) ---
}
