// One picker for every fuzzy pick: a centered popup with a query field over a list (decision 37).
package pearuser

Picker :: struct {}

// (hole picker :tags pearuser :sev gap) no picker; nothing fuzzy is offered anywhere.
picker_draw :: proc(pearuser: ^Pearuser, picker: ^Picker) {
}
