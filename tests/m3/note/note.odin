// One line of text under sc2host: drawn, the window title, and the field sel. An inbox :put
// replaces it with the feed. Usage: sc2host note [text].
package note

import "core:os"
import "core:strings"
import sc2 "../../../libsc2ui/sc2"
import fields "../../../libsc2fields/odin"

main :: proc() {
    screen := sc2.open()
    shared := fields.fields_open()
    if screen == nil || shared == nil {
        os.exit(1)
    }
    copy(screen.app_id[:len(screen.app_id) - 1], "note")
    text := strings.clone(len(os.args) > 1 ? os.args[1] : "")
    changed := true
    for sc2.tick(screen) != 0 {
        length: u32
        if taken := fields.inbox_take(shared, &length); taken != nil {
            line, _, feed := strings.partition(string(taken[:length]), "\x00")
            if line == ":put" {
                delete(text)
                text = strings.clone(feed)
                changed = true
            }
        }
        if changed {
            changed = false
            fields.fields_set(shared, "sel", strings.clone_to_cstring(text, context.temp_allocator))
            title_length := copy(screen.title[:len(screen.title) - 1], text)
            screen.title[title_length] = 0
        }
        draw(screen, text)
        free_all(context.temp_allocator)
    }
    sc2.close(screen)
}

draw :: proc(screen: ^sc2.Screen, text: string) {
    columns, rows := int(screen.columns), int(screen.rows)
    screen.styles[0] = {foreground = screen.host_palette[5], background = screen.host_palette[0]}
    screen.nodes[0] = {kind = sc2.NODE_CELLS, columns = u16(columns), rows = u16(rows),
                       content_width = u16(columns), content_height = u16(rows)}
    for &cell in screen.cells[:columns * rows] {
        cell = sc2.cell(' ', 0)
    }
    column := 0
    for character in text {
        if column == columns {
            break
        }
        screen.cells[column] = sc2.cell(character, 0)
        column += 1
    }
}
