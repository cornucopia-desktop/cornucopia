// A find over a listing's names (ws.md decision 38), and where it started.
package listing

import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"

// The folder, cursor, scroll and selection a find started from, to go back to.
Place :: struct {
    directory:      ui.Path,
    cursor, scroll: int,
    selected:       []bool,
}

place_keep :: proc(listing: ^Listing) -> Place {
    resize(&listing.list.selected, len(listing.entries))  // ui.list sizes it only when drawn
    return {listing.directory, listing.list.cursor, listing.list.scroll, slice.clone(listing.list.selected[:])}
}

// Nothing changes once the listing has gone to another folder.
place_restore :: proc(listing: ^Listing, place: ^Place) {
    if ui.path_string(&listing.directory) != ui.path_string(&place.directory) || len(place.selected) != len(listing.entries) {
        return
    }
    listing.list.cursor, listing.list.scroll = place.cursor, place.scroll
    copy(listing.list.selected[:], place.selected)
    chosen_count(listing)
}

place_free :: proc(place: Place) {
    delete(place.selected)
}

// The entries whose names hold query; case is ignored when query has no capital. None for an
// empty query. Temp-allocated.
find :: proc(listing: ^Listing, query: string) -> []int {
    found := make([dynamic]int, context.temp_allocator)
    if query == "" {
        return found[:]
    }
    ignore_case := strings.to_lower(query, context.temp_allocator) == query
    for entry, index in listing.entries {
        name := ignore_case ? strings.to_lower(entry.name, context.temp_allocator) : entry.name
        if strings.contains(name, query) {
            append(&found, index)
        }
    }
    return found[:]
}

// The cursor on the entry, which alone is selected.
found_select :: proc(listing: ^Listing, index: int) {
    found_cursor(listing, index)
    listing.list.selected[index] = true
    chosen_count(listing)
}

// The cursor on the entry, nothing selected.
found_cursor :: proc(listing: ^Listing, index: int) {
    ui.list_cursor_put(&listing.list, index)
    resize(&listing.list.selected, len(listing.entries))
    slice.fill(listing.list.selected[:], false)
    chosen_count(listing)
}

// These entries selected and no other; the cursor stays.
found_select_all :: proc(listing: ^Listing, found: []int) {
    resize(&listing.list.selected, len(listing.entries))
    slice.fill(listing.list.selected[:], false)
    for index in found {
        listing.list.selected[index] = true
    }
    chosen_count(listing)
}

// The first of found at or past the place's cursor; the first of all when none is.
found_after :: proc(found: []int, place: Place) -> int {
    index, _ := slice.binary_search(found, place.cursor)
    return index < len(found) ? index : 0
}
