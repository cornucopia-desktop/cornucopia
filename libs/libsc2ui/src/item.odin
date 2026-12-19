package ui

import "core:fmt"
import "core:hash"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "core:unicode/utf8"
import raster "libs:libraster/src"
import shapes "libs:libshapes/src"
import mu "../../../vendor/microui"
import "sc2"

// An icon from libraster (decision 13); nil for none.
Icon :: union {
    Icon_Name,
    Icon_Name_In,
    Icon_App,
    Icon_Path,
    Icon_File_Name,
}

Icon_Name :: distinct string  // in the icon theme
// in an application's own icon folder, then the icon theme
Icon_Name_In :: struct {
    folder, name: string,
}
Icon_App :: distinct string   // an app id, through its desktop entry
Icon_Path :: distinct string  // a file: its thumbnail, else and until it is found its type's icon
Icon_File_Name :: distinct string  // a file not on disk, as inside an archive: its type's icon

Item :: struct {
    icon:   Icon,
    label:  string,
    edit:   Maybe(Item_Edit),  // while the label is typed in
    tone:   Tone,
    indent: int,  // columns before it in a line, as a tree's depth; none in a tile
    size:   Maybe(u64),  // bytes, shown where its list shows sizes; none for a folder
    marked: [2]int,  // bytes of label drawn underlined, as a find's match; none when they are equal
}

Tone :: enum {
    Plain,
    Warning,  // base0A, as unsaved
}

// A label typed in: its selection from anchor to head, in characters, the caret at head.
Item_Edit :: struct {
    anchor, head: int,
}

ICON_COLUMNS :: 2  // two cells wide and one tall: about square
SIZE_COLUMNS :: 4

SIZE_UNITS := [?]rune{'B', 'K', 'M', 'G', 'T', 'P', 'E'}

// bytes in SIZE_COLUMNS, right-aligned: "880B", " 12M", "4.2K". Temp-allocated.
size_text :: proc(bytes: u64) -> string {
    value := f64(bytes)
    unit := 0
    for value >= 999.5 && unit < len(SIZE_UNITS) - 1 {
        value /= 1024
        unit += 1
    }
    if unit > 0 && value < 9.95 {
        return fmt.tprintf("%.1f%c", value, SIZE_UNITS[unit])
    }
    return fmt.tprintf("%3d%c", u64(value + 0.5), SIZE_UNITS[unit])
}

// Draws one item in the next layout rect.
item :: proc(app: ^App, shown: Item) {
    item_draw(container_of(app.ctx, State, "ctx"), shown, mu.layout_next(app.ctx), app.ctx.style.colors[.TEXT], 0)
}

// After its indent, the icon over background (RGBA; 0 for none), a column of space, then the
// label, cut at its start to fit.
item_draw :: proc(state: ^State, shown: Item, rect: mu.Rect, plain: mu.Color, background: u32) {
    ctx := &state.ctx
    ink := tone_ink(state, shown.tone, plain)
    indent := min(i32(shown.indent), rect.w)
    rect := rect
    rect.x += indent
    rect.w -= indent
    text := rect
    if shown.icon != nil && rect.w > ICON_COLUMNS {
        icon_draw(state, shown.icon, {rect.x, rect.y, ICON_COLUMNS, 1}, background)
        text.x += ICON_COLUMNS + 1
        text.w -= ICON_COLUMNS + 1
    }
    if edit, editing := shown.edit.?; editing {
        edit_draw(ctx, shown.label, edit, text)
        return
    }
    label := label_cut(shown.label, int(text.w))
    mu.draw_text(ctx, ctx.style.font, label, {text.x, text.y}, ink)
    if from, to := shown.marked[0], shown.marked[1]; to > from && to <= len(label) && label == shown.label {
        at := mu.Vec2{text.x + text_width(nil, label[:from]), text.y}
        mu.draw_text(ctx, face_font({.Underline}), label[from:to], at, ink)
    }
}

@(private = "file")
tone_ink :: proc(state: ^State, tone: Tone, plain: mu.Color) -> mu.Color {
    switch tone {
    case .Plain:
        return plain
    case .Warning:
        return color(palette(state.app)[0xA])
    }
    return plain
}

TILE_LABEL_ROWS :: 2

// A tile, TILE_COLUMNS by TILE_ROWS: the icon as large as fits square above the label's
// centered lines. A label typed in is one line.
tile_draw :: proc(state: ^State, shown: Item, rect: mu.Rect, plain: mu.Color, background: u32) {
    ctx := &state.ctx
    ink := tone_ink(state, shown.tone, plain)
    if shown.icon != nil {
        icon_draw(state, shown.icon, tile_icon_rect(state.app.screen, rect), background)
    }
    label := mu.Rect{rect.x, rect.y + rect.h - TILE_LABEL_ROWS, rect.w, TILE_LABEL_ROWS}
    if edit, editing := shown.edit.?; editing {
        edit_draw(ctx, shown.label, edit, {label.x, label.y, label.w, 1})
        return
    }
    for line, offset in tile_label_lines(shown.label, int(label.w)) {
        mu.draw_text(ctx, ctx.style.font, line, {label.x + (label.w - text_width(nil, line)) / 2, label.y + i32(offset)}, ink)
    }
}

// The icon's square of cells, centered above the label.
tile_icon_rect :: proc(screen: ^sc2.Screen, rect: mu.Rect) -> mu.Rect {
    rows := rect.h - TILE_LABEL_ROWS
    columns := screen.cell_width > 0 ? min(rows * i32(screen.cell_height) / i32(screen.cell_width), rect.w) : 0
    return {rect.x + (rect.w - columns) / 2, rect.y, columns, rows}
}

// A name in a tile: the part before its extension, its start cut with … to fit columns, and the
// extension in the line below. A name with no extension, or a dotfile's, is one line.
// Temp-allocated.
tile_label_lines :: proc(name: string, columns: int) -> []string {
    dot := strings.last_index_byte(name, '.')
    if dot <= 0 {
        lines := make([]string, 1, context.temp_allocator)
        lines[0] = label_cut(name, columns)
        return lines
    }
    lines := make([]string, 2, context.temp_allocator)
    lines[0], lines[1] = label_cut(name[:dot], columns), label_cut(name[dot:], columns)
    return lines
}

// A field over the row's shade, a cell a character, scrolled so the caret shows: the selection
// shaded, the caret a block.
@(private = "file")
edit_draw :: proc(ctx: ^mu.Context, label: string, edit: Item_Edit, rect: mu.Rect) {
    if rect.w <= 0 {
        return
    }
    colors := ctx.style.colors
    characters := utf8.string_to_runes(label, context.temp_allocator)
    first := clamp(edit.head - int(rect.w) + 1, 0, len(characters))
    shown := characters[first:min(first + int(rect.w), len(characters))]
    mu.draw_rect(ctx, rect, colors[.WINDOW_BG])
    start := clamp(min(edit.anchor, edit.head) - first, 0, int(rect.w))
    end := clamp(max(edit.anchor, edit.head) - first, 0, int(rect.w))
    if end > start {
        mu.draw_rect(ctx, {rect.x + i32(start), rect.y, i32(end - start), 1}, colors[.SELECTION_BG])
    }
    mu.draw_text(ctx, ctx.style.font, utf8.runes_to_string(shown, context.temp_allocator), {rect.x, rect.y}, colors[.TEXT])
    caret := edit.head - first
    if caret < 0 || caret >= int(rect.w) {
        return
    }
    mu.draw_rect(ctx, {rect.x + i32(caret), rect.y, 1, 1}, colors[.TEXT])
    if caret < len(shown) {
        mu.draw_text(ctx, ctx.style.font, utf8.runes_to_string(shown[caret:caret + 1], context.temp_allocator), {rect.x + i32(caret), rect.y}, colors[.WINDOW_BG])
    }
}

// text cut at its start to fit columns, with … for what is cut.
label_cut :: proc(text: string, columns: int) -> string {
    width := int(text_width(nil, text))
    if width <= columns {
        return text
    }
    rest := text
    for width > columns - 1 && len(rest) > 0 {
        character, size := utf8.decode_rune_in_string(rest)
        width -= cell_width(character)
        rest = rest[size:]
    }
    return columns > 0 ? strings.concatenate({"…", rest}, context.temp_allocator) : ""
}

// text cut to fit columns with the bytes from start to end kept near the middle, and … for what
// is cut on either side. Temp-allocated.
label_around :: proc(text: string, start, end, columns: int) -> string {
    width := int(text_width(nil, text))
    if width <= columns {
        return text
    }
    if columns <= 0 {
        return ""
    }
    middle := (int(text_width(nil, text[:start])) + int(text_width(nil, text[:end]))) / 2
    left := clamp(middle - columns / 2, 0, width - columns)
    from, to := left, left + columns
    head, tail := "", ""
    if from > 0 {
        from, head = from + 1, "…"
    }
    if to < width {
        to, tail = to - 1, "…"
    }
    return strings.concatenate({head, cells_slice(text, from, to), tail}, context.temp_allocator)
}

// The characters of text wholly inside cells from to to.
@(private = "file")
cells_slice :: proc(text: string, from, to: int) -> string {
    first, last := len(text), len(text)
    started := false
    cell := 0
    for character, offset in text {
        if cell >= from && !started {
            first, started = offset, true
        }
        width := cell_width(character)
        if cell + width > to {
            last = offset
            break
        }
        cell += width
    }
    return text[min(first, last):last]
}

// One icon in rect, over background (RGBA; 0 for none).
icon :: proc(app: ^App, shown: Icon, rect: mu.Rect, background: u32) {
    icon_draw(container_of(app.ctx, State, "ctx"), shown, rect, background)
}

// As large as fits rect. Looked up once per source and size, and kept as libraster gives it;
// painted over each background it is drawn on.
icon_draw :: proc(state: ^State, icon: Icon, rect: mu.Rect, background: u32) {
    images := &state.images
    if state.app.screen.cell_width == 0 || rect.w <= 0 || rect.h <= 0 {
        return
    }
    size := icon_size(state.app.screen, rect)
    source := icon_source(state, icon, size)
    found, known := images.sources[source]
    if !known {
        found = icon_load(state, icon, size)
        images.sources[strings.clone(source)] = found
    }
    pixels, has_pixels := found.?
    if !has_pixels {
        if app_id, is_app := icon.(Icon_App); is_app {
            icon_unknown_draw(state, string(app_id), rect)
        }
        return
    }
    key := fmt.tprintf("icon %x %dx%d %s", background, rect.w, rect.h, source)
    image, painted := images.icons[key]
    if !painted {
        if image, painted = icon_paint(state, pixels, background, rect); !painted {
            return
        }
        images.icons[strings.clone(key)] = image
    }
    append(&images.drawn, image)
    mu.draw_image(&state.ctx, rect, u32(len(images.drawn) - 1))
}

// What its pixels at size are kept under: a file name's type, so files of one type share them.
// Temp-allocated.
@(private = "file")
icon_source :: proc(state: ^State, icon: Icon, size: i32) -> string {
    switch source in icon {
    case Icon_Name:
        return fmt.tprintf("name %d %s", size, source)
    case Icon_Name_In:
        return fmt.tprintf("name in %d %s %s", size, source.folder, source.name)
    case Icon_App:
        return fmt.tprintf("app %d %s", size, source)
    case Icon_Path:
        shown := path_icon(state, string(source), size)
        if shown.thumbnail == .Found {
            return path_source(size, string(source))
        }
        return fmt.tprintf("type %d %s", size, shown.type)
    case Icon_File_Name:
        return fmt.tprintf("type %d %s", size, type_of_name(string(source)))
    }
    return ""
}

// What a path's thumbnail at size is kept under, in the sources and the paths. Temp-allocated.
path_source :: proc(size: i32, path: string) -> string {
    return fmt.tprintf("path %d %s", size, path)
}

// (hole third-party-thumbnails :tags (perf ui raster) :sev polish) path_icon queues thumbnails only for images and 3D models; showing pre-cached video/PDF thumbnails made by other apps needs a cheap cache-hit probe.
// What a file's icon at size is so far. The thumbnail of an image or a 3D model is asked for at size
// the first time it is drawn.
@(private)
path_icon :: proc(state: ^State, path: string, size: i32) -> Path_Icon {
    paths := &state.images.paths
    key := path_source(size, path)
    if shown, known := paths[key]; known {
        return shown
    }
    shown := Path_Icon{type_of_name(filepath.base(path)), .None}
    file := strings.clone_to_cstring(path, context.temp_allocator)
    status: linux.Stat  // not os.stat, which opens the file and waits forever on a pipe
    if linux.stat(file, &status) == .NONE {
        switch {
        case linux.S_ISDIR(status.mode):
            shown.type = "inode/directory"
        case linux.S_ISREG(status.mode) && (strings.has_prefix(string(shown.type), "image/") || raster.model_named(file)):
            shown.thumbnail = .Asked
            thumbnail_ask(&state.images.thumbnails, path, size)
        }
    }
    paths[strings.clone(key)] = shown
    return shown
}

// The name's mime type, kept by libraster, whose lookup is cheap enough to ask each time.
@(private = "file")
type_of_name :: proc(name: string) -> cstring {
    return raster.type_of_name(strings.clone_to_cstring(name, context.temp_allocator))
}

// Pixels of a square that fits rect's cells.
icon_size :: proc(screen: ^sc2.Screen, rect: mu.Rect) -> i32 {
    return min(rect.w * i32(screen.cell_width), rect.h * i32(screen.cell_height))
}

// The icon at size, or nil when libraster finds nothing. A found thumbnail is put in the sources
// when its answer is taken, so a path here is its type's.
@(private = "file")
icon_load :: proc(state: ^State, icon: Icon, size: i32) -> Maybe(raster.Image) {
    found: raster.Image
    ok: bool
    switch source in icon {
    case Icon_Name:
        ok = raster.icon_by_name(strings.clone_to_cstring(string(source), context.temp_allocator), size, &found)
    case Icon_Name_In:
        name := strings.clone_to_cstring(source.name, context.temp_allocator)
        ok = raster.icon_by_name_in(strings.clone_to_cstring(source.folder, context.temp_allocator), name, size, &found) ||
            raster.icon_by_name(name, size, &found)
    case Icon_App:
        ok = raster.icon_by_app(strings.clone_to_cstring(string(source), context.temp_allocator), size, &found)
    case Icon_Path:
        ok = raster.icon_by_type(path_icon(state, string(source), size).type, size, &found)
    case Icon_File_Name:
        ok = raster.icon_by_type(type_of_name(string(source)), size, &found)
    }
    if !ok {
        return nil
    }
    return found
}

// An app with no icon gets a ? in an accent its id picks, the same each time.
icon_unknown_draw :: proc(state: ^State, app_id: string, rect: mu.Rect) {
    choice := int(hash.fnv32a(transmute([]u8)app_id) % 7)
    box(state, rect, shapes.colored(accent(state.app, choice, 6)), '?', color_word(state.ctx.style.colors[.TEXT]))
}

// found centered on rect's cells, over background; false when the pixel budget is spent.
@(private = "file")
icon_paint :: proc(state: ^State, found: raster.Image, background: u32, rect: mu.Rect) -> (image: Image, ok: bool) {
    screen := state.app.screen
    width, height := int(rect.w) * int(screen.cell_width), int(rect.h) * int(screen.cell_height)
    pixels: []u32
    image, pixels = image_store(&state.images, screen, width, height) or_return
    for &target in pixels {
        target = pixel(background)
    }
    left, top := (width - int(found.width)) / 2, (height - int(found.height)) / 2
    for row in 0 ..< int(found.height) {
        for column in 0 ..< int(found.width) {
            source := found.pixels[row * int(found.width) + column]
            target := &pixels[(top + row) * width + left + column]
            alpha := source >> 24
            if background == 0 || alpha == 255 {
                target^ = source
            } else if alpha > 0 {
                target^ = pixel(shapes.mix(background, pixel(source) | 0xff, i32(alpha), 255))
            }
        }
    }
    return image, true
}
