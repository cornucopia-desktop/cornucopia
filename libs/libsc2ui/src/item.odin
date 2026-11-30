package ui

import "core:fmt"
import "core:hash"
import "core:strings"
import "core:unicode/utf8"
import icons "libs:libicons/src"
import shapes "libs:libshapes/src"
import mu "../../../vendor/microui"
import uni "../../../vendor/uni"

// An icon from libicons (decision 13); nil for none.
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
Icon_Path :: distinct string  // a file: its thumbnail, else its type's icon
Icon_File_Name :: distinct string  // a file not on disk, as inside an archive: its type's icon

Item :: struct {
    icon:  Icon,
    label: string,
}

ICON_COLUMNS :: 2  // two cells wide and one tall: about square

// Draws one item in the next layout rect.
item :: proc(app: ^App, shown: Item) {
    item_draw(container_of(app.ctx, State, "ctx"), shown, mu.layout_next(app.ctx), app.ctx.style.colors[.TEXT], 0)
}

// The icon over background (RGBA; 0 for none), a column of space, then the label, cut at its
// start to fit.
item_draw :: proc(state: ^State, shown: Item, rect: mu.Rect, ink: mu.Color, background: u32) {
    ctx := &state.ctx
    text := rect
    if shown.icon != nil && rect.w > ICON_COLUMNS {
        icon_draw(state, shown.icon, {rect.x, rect.y, ICON_COLUMNS, 1}, background)
        text.x += ICON_COLUMNS + 1
        text.w -= ICON_COLUMNS + 1
    }
    mu.draw_text(ctx, ctx.style.font, label_cut(shown.label, int(text.w)), {text.x, text.y}, ink)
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
        width -= max(uni.rune_width(character), 0)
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
        width := max(uni.rune_width(character), 0)
        if cell + width > to {
            last = offset
            break
        }
        cell += width
    }
    return text[min(first, last):last]
}

// One icon in rect, ICON_COLUMNS wide, over background (RGBA; 0 for none).
icon :: proc(app: ^App, shown: Icon, rect: mu.Rect, background: u32) {
    icon_draw(container_of(app.ctx, State, "ctx"), shown, rect, background)
}

icon_draw :: proc(state: ^State, icon: Icon, rect: mu.Rect, background: u32) {
    images := &state.images
    if state.app.screen.cell_width == 0 {
        return
    }
    key: string
    switch source in icon {
    case Icon_Name:
        key = fmt.tprintf("name %x %s", background, source)
    case Icon_Name_In:
        key = fmt.tprintf("name in %x %s %s", background, source.folder, source.name)
    case Icon_App:
        key = fmt.tprintf("app %x %s", background, source)
    case Icon_Path:
        key = fmt.tprintf("path %x %s", background, source)
    case Icon_File_Name:
        key = fmt.tprintf("file name %x %s", background, source)
    }
    image, known := images.icons[key]
    if !known {
        image = icon_paint(state, icon, background)
        images.icons[strings.clone(key)] = image
    }
    if image.width > 0 {
        append(&images.drawn, image)
        mu.draw_image(&state.ctx, rect, u32(len(images.drawn) - 1))
    } else if app_id, is_app := icon.(Icon_App); is_app {
        icon_unknown_draw(state, string(app_id), rect)
    }
}

// An app with no icon gets a ? in an accent its id picks, the same each time.
icon_unknown_draw :: proc(state: ^State, app_id: string, rect: mu.Rect) {
    choice := int(hash.fnv32a(transmute([]u8)app_id) % 7)
    box(state, rect, shapes.colored(accent(state.app, choice, 6)), '?', color_word(state.ctx.style.colors[.TEXT]))
}

// The icon centered on the two cells, over background; no width when libicons finds nothing.
icon_paint :: proc(state: ^State, icon: Icon, background: u32) -> Image {
    screen := state.app.screen
    width, height := ICON_COLUMNS * int(screen.cell_width), int(screen.cell_height)
    size := i32(min(width, height))
    found: icons.Image
    ok: bool
    switch source in icon {
    case Icon_Name:
        ok = icons.by_name(strings.clone_to_cstring(string(source), context.temp_allocator), size, &found)
    case Icon_Name_In:
        name := strings.clone_to_cstring(source.name, context.temp_allocator)
        ok = icons.by_name_in(strings.clone_to_cstring(source.folder, context.temp_allocator), name, size, &found) ||
            icons.by_name(name, size, &found)
    case Icon_App:
        ok = icons.by_app(strings.clone_to_cstring(string(source), context.temp_allocator), size, &found)
    case Icon_Path:
        ok = icons.by_path(strings.clone_to_cstring(string(source), context.temp_allocator), size, &found)
    case Icon_File_Name:
        ok = icons.by_type(icons.type_of_name(strings.clone_to_cstring(string(source), context.temp_allocator)), size, &found)
    }
    if !ok {
        return {}
    }
    defer icons.free(&found)
    image, pixels, stored := image_store(&state.images, screen, width, height)
    if !stored {
        return {}
    }
    for &target in pixels {
        target = pixel(background)
    }
    left, top := (width - int(found.width)) / 2, (height - int(found.height)) / 2
    for row in 0 ..< int(found.height) {
        for column in 0 ..< int(found.width) {
            color := pixel(found.pixels[row * int(found.width) + column])
            target := &pixels[(top + row) * width + left + column]
            if background != 0 {
                color = shapes.mix(background, color | 0xff, i32(color & 0xff), 255)
            }
            target^ = pixel(color)
        }
    }
    return image
}
