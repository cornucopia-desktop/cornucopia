// pome's links, with no window.
// Usage: helper scan LEFT ROW_TEXT...   each row's links: row, kind, first cell, cells, target
//        helper nearest ROW CELL DIRECTION [rows=FIRST-PAST] ROW:CELL:CELLS...   the index lit, or none
//        helper leftmost ROW CELL DIRECTION ...   as nearest, for the first up or down
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import links "../../../pome/src/links"

found: links.Found

main :: proc() {
    switch os.args[1] {
    case "scan":
        left := number(os.args[2])
        for row_text, row in os.args[3:] {
            runes := utf8.string_to_runes(row_text)
            starts := make([]int, len(runes) + 1)
            for column in 0 ..= len(runes) {
                starts[column] = column
            }
            links.scan(&found, row, runes, starts, left)
        }
        for &link in found.links[:found.count] {
            fmt.println(link.at.row, link.kind, link.at.cell, link.cells, links.target(&link))
        }
    case "nearest", "leftmost":
        from := links.Cell{number(os.args[2]), number(os.args[3])}
        direction, _ := fmt.string_to_enum_value(links.Direction, os.args[4])
        rows := [2]int{min(int), max(int)}
        places := os.args[5:]
        if strings.has_prefix(places[0], "rows=") {
            first, _, past := strings.partition(places[0][5:], "-")
            rows = {number(first), number(past)}
            places = places[1:]
        }
        for place in places {
            parts := strings.split(place, ":")
            found.links[found.count] = {at = {number(parts[0]), number(parts[1])}, cells = number(parts[2])}
            found.count += 1
        }
        index, ok := links.nearest(&found, from, direction, rows)
        if os.args[1] == "leftmost" {
            index, ok = links.leftmost(&found, from.row, direction, rows)
        }
        if ok {
            fmt.println(index)
        } else {
            fmt.println("none")
        }
    }
}

number :: proc(text: string) -> int {
    value, _ := strconv.parse_int(text)
    return value
}
