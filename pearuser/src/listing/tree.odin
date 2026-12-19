package listing

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import ui "libs:libsc2ui/src"
import mu "../../../vendor/microui"

TREE_INDENT :: 2  // columns a depth, an icon's width

// A folder's entries, each opened folder's own under it, a depth in. Pure navigation: it never
// goes anywhere, its folder is the root's alone, and nothing in it is selected.
Tree :: struct {
    root:    ui.Path,
    problem: os.Error,  // from reading the root
    opened:  map[string]struct {},  // folders whose entries show, by path
    rows:    [dynamic]Tree_Row,
    list:    ui.List,
}

Tree_Row :: struct {
    path:         string,
    depth:        int,
    is_directory: bool,
    problem:      os.Error,  // from reading an opened folder
}

// The tree of root, every folder closed.
tree_open :: proc(tree: ^Tree, root: string) {
    for folder in tree.opened {
        delete(folder)
    }
    clear(&tree.opened)
    ui.path_set(&tree.root, root)
    ui.list_rest(&tree.list)
    tree.list.cursor, tree.list.scroll = 0, 0
    tree_read(tree)
}

// Read again, the cursor kept on its row's path while it is there.
tree_refresh :: proc(tree: ^Tree) {
    tree_read(tree)
}

// Return, or a double click, on a folder opens it in place, or closes it; left closes the
// cursor's folder, else the one holding its row. A file entered is handed back, for a tab,
// temp-allocated.
tree_draw :: proc(app: ^ui.App, tree: ^Tree, unsaved: []string) -> (file: string, opened: bool) {
    ctx := app.ctx
    mu.layout_row(ctx, {-1}, -1)
    if tree.problem != nil {
        mu.label(ctx, os.error_string(tree.problem))
        return
    }
    focused := ui.list_focused(app, &tree.list)
    result := ui.list(app, &tree.list, len(tree.rows), Tree_Rows{tree, unsaved}, tree_row)
    if !focused || len(tree.rows) == 0 {
        return
    }
    row := tree.rows[tree.list.cursor]
    if .SUBMIT in result && row.is_directory {
        tree_toggle(tree, row.path)
    } else if .SUBMIT in result {
        return strings.clone(row.path, context.temp_allocator), true  // a refresh frees the row's
    } else if ui.navigation_presses(app)[.LEFT] > 0 {
        tree_fold(tree)
    }
    return
}

// The entry at the cursor. Temp-allocated.
tree_cursor_path :: proc(tree: ^Tree) -> (path: string, found: bool) {
    if tree.list.cursor >= len(tree.rows) {
        return
    }
    return strings.clone(tree.rows[tree.list.cursor].path, context.temp_allocator), true
}

// An opened folder closes; else it opens, its entries under it.
tree_toggle :: proc(tree: ^Tree, folder: string) {
    if folder in tree.opened {
        key, _ := delete_key(&tree.opened, folder)
        delete(key)
    } else {
        tree.opened[strings.clone(folder)] = {}
    }
    tree_read(tree)
}

// The cursor's folder closes when opened; else the folder holding its row, the cursor going to it.
@(private = "file")
tree_fold :: proc(tree: ^Tree) {
    row := tree.rows[tree.list.cursor]
    if row.path in tree.opened {
        tree_toggle(tree, row.path)
        return
    }
    for index := tree.list.cursor - 1; index >= 0; index -= 1 {
        if tree.rows[index].depth < row.depth {
            ui.list_cursor_put(&tree.list, index)
            tree_toggle(tree, tree.rows[index].path)
            return
        }
    }
}

@(private = "file")
tree_read :: proc(tree: ^Tree) {
    cursor_path, has_cursor := tree_cursor_path(tree)
    for row in tree.rows {
        delete(row.path)
    }
    clear(&tree.rows)
    tree.problem = tree_rows_append(tree, ui.path_string(&tree.root), 0)
    if !has_cursor {
        return
    }
    for row, index in tree.rows {
        if row.path == cursor_path {
            ui.list_cursor_put(&tree.list, index)
            return
        }
    }
}

// folder's entries at depth, an opened folder's own after it, a depth in.
@(private = "file")
tree_rows_append :: proc(tree: ^Tree, folder: string, depth: int) -> os.Error {
    entries, problem := entries_of(folder)
    for entry in entries {
        path, _ := filepath.join({folder, entry.name})
        append(&tree.rows, Tree_Row{path = path, depth = depth, is_directory = entry.is_directory})
        if entry.is_directory && path in tree.opened {
            index := len(tree.rows) - 1
            tree.rows[index].problem = tree_rows_append(tree, path, depth + 1)
        }
    }
    return problem
}

// Sorted. Temp-allocated.
@(private = "file")
entries_of :: proc(folder: string) -> (entries: []Entry, problem: os.Error) {
    context.allocator = context.temp_allocator
    read: [dynamic]Entry
    problem = folder_read(&read, folder)
    slice.sort_by(read[:], entry_less)
    return read[:], problem
}

@(private = "file")
Tree_Rows :: struct {
    tree:    ^Tree,
    unsaved: []string,  // paths of texts changed in tabs and not saved
}

// An opened folder's icon is an open one; one it could not read says why, in the warning tone,
// as does an unsaved file, a * after it.
@(private = "file")
tree_row :: proc(app: ^ui.App, rows: Tree_Rows, index: int) -> ui.Item {
    row := rows.tree.rows[index]
    shown := ui.Item{icon = ui.Icon_Path(row.path), label = filepath.base(row.path), indent = row.depth * TREE_INDENT}
    if row.path in rows.tree.opened {
        shown.icon = ui.Icon_Name("folder-open")
    }
    if row.problem != nil {
        shown.label, shown.tone = fmt.tprintf("%s: %s", shown.label, os.error_string(row.problem)), .Warning
    } else if slice.contains(rows.unsaved, row.path) {
        shown.label, shown.tone = fmt.tprintf("%s*", shown.label), .Warning
    }
    return shown
}
