// Binding for vendor/sc2/include/sc2.h, whose comments hold the rules. Names are the C ones
// without sc2_ and SC2_; tests/sc2_layout checks every size, offset and constant against it.
package sc2

foreign import library "../../../../vendor/sc2/build/libsc2.a"

TEXT_CAPACITY :: 4096
PASTE_CAPACITY :: 67108864
COPY_CAPACITY :: 67108864
DRAG_CAPACITY :: 1048576
DRAG_ICON_CAPACITY :: 512
CELL_CAPACITY :: 16777216
PIXEL_CAPACITY :: 1073741824

Cell :: u32

CELL_CODEPOINT_SHIFT :: 0
CELL_STYLE_SHIFT :: 21
CELL_WIDE_SHIFT :: 31

STYLE_CAPACITY :: 1024

Style :: struct {
    foreground, background:  u32,
    bold, italic, underline: u8,
}

NODE_EMPTY :: 0
NODE_CELLS :: 1
NODE_PIXELS :: 2

PASTE_CLIPBOARD :: 0
PASTE_DROP :: 1

DATA_TEXT :: 1
DATA_URI_LIST :: 2
DATA_HTML :: 4
DATA_PNG :: 8
DATA_JPEG :: 16
DATA_WEBP :: 32
DATA_AVIF :: 64
DATA_PATHS :: 128

DRAG_NONE :: 0
DRAG_PATHS :: 1

ACTION_NONE :: 0
ACTION_COPY :: 1
ACTION_MOVE :: 2

MOUSE_LEFT :: 0
MOUSE_RIGHT :: 1
MOUSE_MIDDLE :: 2
MOUSE_SIDE :: 3
MOUSE_EXTRA :: 4
MOUSE_FORWARD :: 5
MOUSE_BACK :: 6
MOUSE_TASK :: 7

MOUSE_OUTSIDE :: 255

SURFACE_WINDOW :: 0
SURFACE_PANEL :: 1
SURFACE_POPUP :: 2

FONT_FILE :: 0
FONT_BUILT_IN :: 1

POSITION_CENTER :: 0
POSITION_TOP :: 1
POSITION_BOTTOM :: 2
POSITION_LEFT :: 3
POSITION_RIGHT :: 4
POSITION_TOP_LEFT :: 5
POSITION_TOP_RIGHT :: 6
POSITION_BOTTOM_LEFT :: 7
POSITION_BOTTOM_RIGHT :: 8

EXIT_RETURN :: 0
EXIT_HAND_OFF :: 1
EXIT_CLOSE :: 2

EXIT_COMMAND_CAPACITY :: 4096
EXIT_WORD_CAPACITY :: 64

Node :: struct {
    storage_offset:                u32,
    sequence:                      u32,
    column, row:                   i16,
    columns, rows:                 u16,
    content_width, content_height: u16,
    kind:                          u8,
    parent:                        u8,
    scroll_column, scroll_row:     u8,
}

Screen :: struct {
    pixels:                  [PIXEL_CAPACITY]u8,
    cells:                   [CELL_CAPACITY]Cell,
    paste:                   [PASTE_CAPACITY]u8,
    copy:                    [COPY_CAPACITY]u8,
    drag:                    [DRAG_CAPACITY]u8,

    text:                    [TEXT_CAPACITY]u32,
    key_transitions:         [512]u8,
    host_font_path:          [256]u8,
    composition:             [32]u32,
    host_palette:            [16]u32,
    mouse_transitions:       [8]u8,
    text_write_index:        u32,
    paste_sequence:          u32,
    paste_length:            u32,
    end_sequence:            u32,
    wheel_total:             i32,
    columns, rows:           u16,
    cell_width, cell_height: u16,
    mouse_column, mouse_row: i16,
    drop_column, drop_row:   i16,
    drag_column, drag_row:   i16,
    mouse_node:              u8,
    drop_node:               u8,
    drop_action:             u8,
    drag_node:               u8,
    dragged_over:            u8,
    drag_offered:            u8,
    drag_running:            u8,
    paste_offered:           u8,
    paste_source:            u8,
    paste_data:              u8,
    closed:                  u8,
    host_font_kind:          u8,

    styles:                  [STYLE_CAPACITY]Style,
    nodes:                   [255]Node,

    title:                   [256]u8,
    app_id:                  [64]u8,
    parent:                  [128]u8,  // an xdg-foreign v2 handle; empty sets none
    surface_columns:         u16,
    surface_rows:            u16,
    surface_kind:            u8,
    surface_position:        u8,
    surface_close_on_leave:  u8,

    paste_request:           u32,
    copy_sequence:           u32,
    copy_length:             u32,
    paste_request_data:      u8,
    copy_data:               u8,

    drag_length:             u32,
    drag_icon_offset:        u32,
    drag_icon_width:         u16,
    drag_icon_height:        u16,
    drag_icon_left:          i16,
    drag_icon_top:           i16,
    drag_kind:               u8,
    drag_press:              u8,
    drop_preference:         u8,
    drag_icon_shown:         u8,

    exit_command:            [EXIT_COMMAND_CAPACITY]u8,
    exit_command_length:     u16,
    exit_kind:               u8,

    tick_rate:               u16,
    idle_tick_rate:          u16,
}

MAGIC :: 0x322a6373
VERSION :: 12

Header :: struct {
    magic, version:  u32,
    input_sequence:  u32,
    commit_sequence: u32,
    page_rest:       [4080]u8,
}

Shared :: struct {
    header:    Header,
    screen:    Screen,
    incoming:  Screen,
    committed: Screen,
}

@(default_calling_convention = "c", link_prefix = "sc2_")
foreign library {
    // (hole sc2-open-fds :tags ui :sev gap) libsc2 change: sc2_open takes its fds only from the env, into one static Program, so a second screen fails; needs an open from given memfd, commit and input fds.
    open :: proc() -> ^Screen ---
    // (hole sc2-tick-split :tags ui :sev gap) libsc2 change: sc2_tick commits, then sleeps in its own wait; an outside loop needs commit and receive apart, the input fd and the next due time.
    tick :: proc(screen: ^Screen) -> i32 ---
    wake :: proc(screen: ^Screen) ---
    hand_off :: proc(screen: ^Screen, command: [^]cstring) -> i32 ---
    close_window :: proc(screen: ^Screen) ---
    close :: proc(screen: ^Screen) ---
}

cell :: proc(codepoint: rune, style: u16, wide := false) -> Cell {
    return Cell(codepoint) << CELL_CODEPOINT_SHIFT | Cell(style) << CELL_STYLE_SHIFT | Cell(wide) << CELL_WIDE_SHIFT
}
