-- pearline's shipped ops and shorthands, as ../../libs/libpearline/README.md says. They make
-- the choices; the pearuser table's primitives only do. Yours, in ~/.config/pearuser/pearline.lua,
-- replace these by name, unless a --IGNORE line follows yours:
--   function pearline.upper() return line_input():upper() end

-- Shared by the ops, global so an op copied into your file still reaches them.
helpers = {}

function helpers.lines(text)
    local found = {}
    for line in text:gmatch("[^\n]+") do found[#found + 1] = line end
    return found
end

-- The words given, else the input's lines.
function helpers.given(...)
    if select("#", ...) > 0 then return { ... } end
    return helpers.lines(line_input())
end

function helpers.number(word)
    local value = math.tointeger(tonumber(word))
    if value == nil then error(string.format("%q is not a whole number", tostring(word)), 0) end
    return value
end

function helpers.quoted(word)
    return "'" .. word:gsub("'", [['\'']]) .. "'"
end

-- A path relative to the workspace when inside it.
function helpers.shown_path(path)
    local workspace = pearuser.workspace.folder():gsub("/+$", "") .. "/"
    if path:sub(1, #workspace) == workspace then return path:sub(#workspace + 1) end
    return path
end

-- One of PLACES, each PATH:LINE:COLUMN, picked by its shown path and line.
function helpers.place_pick(places)
    local rows = {}
    for _, place in ipairs(places) do
        local path, line = place:match("^(.*):(%d+):%d+$")
        rows[#rows + 1] = { label = helpers.shown_path(path) .. ":" .. line, value = place }
    end
    return pearuser.pick.row(rows)
end

function helpers.object_select(what, part)
    if not pearuser.text.select_object(pearuser.tabs.shown(), what, part) then
        pearuser.say("no " .. what .. " to select")
    end
end

-- The paths, and the folder they go to: the last word.
function helpers.paths_and_folder(name, ...)
    local words = { ... }
    if #words < 2 then error(name .. " takes paths, then a folder", 0) end
    local folder = table.remove(words)
    for index, path in ipairs(words) do words[index] = pearuser.paths.resolve(path) end
    return words, pearuser.paths.resolve(folder)
end

-- A text tab's selected text; a listing's selected paths.
function pearline.selection()
    local shown = pearuser.tabs.shown()
    if pearuser.tabs.view(shown) == "text" then return pearuser.text.selection(shown) end
    return pearuser.listing.selection(shown)
end

-- The workspace: the workspace terminal's folder.
function pearline.workspace()
    return pearuser.workspace.folder()
end

defshorthand("s", pearline.selection)
defshorthand("w", pearline.workspace)

-- Show tab NUMBER of the shown tab's kind, counted from 1.
function pearline.show_tab(word)
    local number = helpers.number(word)
    local ring = pearuser.tabs.ring(pearuser.tabs.kind(pearuser.tabs.shown()))
    if ring[number] == nil then error(string.format("no tab %d of this kind", number), 0) end
    pearuser.tabs.show(ring[number])
end

-- STEP tabs on round the shown tab's kind, back for a negative STEP.
function helpers.ring_step(step)
    local shown = pearuser.tabs.shown()
    local ring = pearuser.tabs.ring(pearuser.tabs.kind(shown))
    for position, tab in ipairs(ring) do
        if tab == shown then return pearuser.tabs.show(ring[(position - 1 + step) % #ring + 1]) end
    end
end

-- Show the next tab of the shown tab's kind, the first again after the last.
function pearline.next_tab()
    helpers.ring_step(1)
end

-- Show the tab before the shown one of its kind, the last again before the first.
function pearline.previous_tab()
    helpers.ring_step(-1)
end

-- Show the KIND tab shown last. KIND is files, editor, terminal, grammar or overlay.
function pearline.show_kind(kind)
    pearuser.tabs.show(pearuser.tabs.latest(kind))
end

-- Show the workspace terminal, terminal 1.
function pearline.show_workspace_terminal()
    pearuser.tabs.show(0)
end

-- Each path given, or each line of the input, through open; PATH:LINE and PATH:LINE:COLUMN put
-- a file's caret there.
function helpers.open_each(open, ...)
    for _, path in ipairs(helpers.given(...)) do
        local resolved = pearuser.paths.resolve(path)
        local file, line, column = resolved:match("^(.*):(%d+):(%d+)$")
        if not file then file, line = resolved:match("^(.*):(%d+)$") end
        if file and not pearuser.paths.exists(resolved) then
            pearuser.tabs.open_at(file, helpers.number(line), column and helpers.number(column) or 1)
        else
            open(resolved)
        end
    end
end

-- Open each PATH, or each line of the input; a file open already shows its tab, a folder opens
-- in the files tab shown last. PATH:LINE opens a file with the caret on LINE; PATH:LINE:COLUMN,
-- on that column of it.
function pearline.open_tab(...)
    helpers.open_each(pearuser.tabs.open, ...)
end

-- Open each PATH, or each line of the input, as open_tab does, but a folder in a new tab.
function pearline.new_tab(...)
    helpers.open_each(pearuser.tabs.open_new, ...)
end

-- Open a terminal tab in the workspace.
function pearline.new_terminal()
    pearuser.tabs.open_terminal(pearuser.workspace.folder())
end

-- Close tab NUMBER, or the shown one.
function pearline.close_tab(word)
    pearuser.tabs.close(word and helpers.number(word) or pearuser.tabs.shown())
end

-- Lock the shown tab, or unlock it: an unlocked listing or terminal follows the workspace.
function pearline.toggle_lock()
    local shown = pearuser.tabs.shown()
    if pearuser.tabs.locked(shown) then pearuser.tabs.unlock(shown) else pearuser.tabs.lock(shown) end
end

-- Show the sidebar, or hide it.
function pearline.toggle_sidebar()
    if pearuser.sidebar.shown() then pearuser.sidebar.hide() else pearuser.sidebar.show() end
end

-- Give the keys to the sidebar, showing it, or back to the area.
function pearline.switch_pane()
    if pearuser.sidebar.focused() then return pearuser.sidebar.unfocus() end
    pearuser.sidebar.show()
    pearuser.sidebar.focus()
end

-- Lay the shown tab's folder out as a grid, or as lines when it is one; the folders under it with
-- no shape of their own follow it.
function pearline.toggle_grid()
    local folder = pearuser.tabs.folder(pearuser.tabs.shown())
    pearuser.listing.set_shape(folder, pearuser.listing.shape(folder) == "grid" and "lines" or "grid")
end

-- Show the panel right of the area, or hide it.
function pearline.toggle_preview()
    if pearuser.preview.shown() then pearuser.preview.hide() else pearuser.preview.show() end
end

-- Make the shown tab a shell in its folder.
function pearline.make_terminal()
    local shown = pearuser.tabs.shown()
    pearuser.tabs.make_terminal(shown, pearuser.tabs.folder(shown))
end

-- Make the shown tab a listing of its folder, unless it is a terminal running a job.
function pearline.make_listing()
    local shown = pearuser.tabs.shown()
    pearuser.tabs.make_listing(shown, pearuser.tabs.folder(shown))
end

-- Make FOLDER, or the shown tab's folder, the workspace: the workspace terminal cds there.
function pearline.make_workspace(folder)
    pearuser.workspace.go(folder and pearuser.paths.resolve(folder) or pearuser.tabs.folder(pearuser.tabs.shown()))
end

-- Show the grammar tab, opening it if none is.
function pearline.show_grammars()
    pearuser.tabs.show(pearuser.tabs.grammars())
end

-- Go to FOLDER, or the input's, in the shown pearuser.listing.
function pearline.go_to(...)
    pearuser.listing.go(pearuser.tabs.shown(), pearuser.paths.resolve(helpers.given(...)[1]))
end

-- Go to the folder above in the shown listing, the cursor on the folder left.
function pearline.go_up()
    pearuser.listing.up(pearuser.tabs.shown())
end

-- Go back in the shown listing's history.
function pearline.back()
    pearuser.listing.back(pearuser.tabs.shown())
end

-- Go forward in the shown listing's history.
function pearline.forward()
    pearuser.listing.forward(pearuser.tabs.shown())
end

-- Select each PATH, or each line of the input, in the shown listing, and nothing else.
function pearline.select_paths(...)
    local paths = helpers.given(...)
    for index, path in ipairs(paths) do paths[index] = pearuser.paths.resolve(path) end
    pearuser.listing.select(pearuser.tabs.shown(), paths)
end

-- Put the input in place of the shown text tab's selection, or at the caret.
function pearline.replace_selection()
    pearuser.text.replace_selection(pearuser.tabs.shown(), line_input())
end

-- Move the caret to WHERE: left, right, up, down, word_previous, word_next, paragraph_previous,
-- paragraph_next, line_start, line_end, page_up, page_down, text_start or text_end.
function pearline.move_caret(where)
    pearuser.text.move(pearuser.tabs.shown(), where)
end

-- Extend the selection to WHERE, as move_caret names it.
function pearline.extend_selection(where)
    pearuser.text.extend(pearuser.tabs.shown(), where)
end

-- Delete the selection, or from the caret to WHERE, as move_caret names it.
function pearline.delete_to(where)
    pearuser.text.delete(pearuser.tabs.shown(), where)
end

-- Start a new line, indented as the caret's.
function pearline.new_line()
    pearuser.text.new_line(pearuser.tabs.shown())
end

-- Put a tab in place of the selection, or at the caret.
function pearline.insert_tab()
    pearuser.text.replace_selection(pearuser.tabs.shown(), "\t")
end

-- Indent the selected lines; with nothing selected, put an indent unit at the caret, as (text
-- :indent) in pearuser.conf sets it.
function pearline.indent_or_insert_indent()
    local shown = pearuser.tabs.shown()
    if pearuser.text.has_selection(shown) then
        pearuser.text.indent(shown)
    else
        pearuser.text.insert_indent(shown)
    end
end

-- Indent the lines the selection or caret is on by one unit.
function pearline.indent_lines()
    pearuser.text.indent(pearuser.tabs.shown())
end

-- Take one indent unit off the lines the selection or caret is on.
function pearline.dedent_lines()
    pearuser.text.dedent(pearuser.tabs.shown())
end

-- Comment the lines the selection or caret is on, or uncomment them when they all are, in the
-- language at the caret.
function pearline.toggle_comment()
    pearuser.text.comment_toggle(pearuser.tabs.shown())
end

-- Move the lines the selection or caret is on one line in DIRECTION: up or down.
function pearline.move_lines(direction)
    pearuser.text.move_lines(pearuser.tabs.shown(), direction)
end

-- Copy the lines the selection or caret is on, in DIRECTION: up or down. Down, the caret goes
-- onto the copy; up, it stays on the copy above.
function pearline.duplicate_lines(direction)
    pearuser.text.duplicate_lines(pearuser.tabs.shown(), direction)
end

-- Drop the selection, keeping one caret where it ends.
function pearline.collapse_selection()
    pearuser.text.collapse(pearuser.tabs.shown())
end

-- The definition of the name at the caret, from the shown text's language servers, as
-- PATH:LINE:COLUMN; of more than one, the one picked.
function pearline.caret_word_definition()
    local places = pearuser.language_servers.definition(pearuser.tabs.shown())
    if #places == 0 then error("no definition found", 0) end
    if #places == 1 then return places[1] end
    return helpers.place_pick(places)
end

-- Format the shown text with languages.toml's formatter, else its language servers; one undo step.
function pearline.format()
    if not pearuser.language_servers.format(pearuser.tabs.shown()) then
        error("nothing formats this text", 0)
    end
end

-- Rename the word at the shown text's caret to NEW wherever its language servers find it. The
-- lines it changes are listed first; ctrl+enter applies them, escape changes nothing.
function pearline.rename_caret_word(new)
    pearuser.say(pearuser.language_servers.rename(pearuser.tabs.shown(), new))
end

-- Rename OLD to NEW wherever the shown text's language servers find it, the caret left alone:
-- OLD is found by its exact name among their workspace symbols, picked when there are several.
function pearline.rename_symbol(old, new)
    local tab = pearuser.tabs.shown()
    local places = pearuser.language_servers.symbols(tab, old)
    if #places == 0 then error("no symbol named " .. old, 0) end
    local place = #places == 1 and places[1] or helpers.place_pick(places)
    local path, line, column = place:match("^(.*):(%d+):(%d+)$")
    pearuser.say(pearuser.language_servers.rename_at(tab, path, helpers.number(line), helpers.number(column), new))
end
--DISABLED

-- Stage rename_caret_word, for the new name to follow.
function pearline.stage_rename()
    pearuser.command_line.stage("rename_caret_word")
end

-- A reference to the name at the caret, picked, as PATH:LINE:COLUMN; its declaration is one.
function pearline.caret_word_references()
    local places = pearuser.language_servers.references(pearuser.tabs.shown())
    if #places == 0 then error("no references found", 0) end
    return helpers.place_pick(places)
end

-- Open a completion list at the caret, from the shown text's language servers.
function pearline.complete()
    pearuser.text.complete(pearuser.tabs.shown())
end

-- Find in the shown text or listing: a popup on the right, all then each match.
function pearline.find()
    pearuser.find.open(pearuser.tabs.shown())
end

-- Select the whole text.
function pearline.select_all()
    pearuser.text.select_all(pearuser.tabs.shown())
end

-- Select the caret's line.
function pearline.select_line()
    pearuser.text.select_line(pearuser.tabs.shown())
end

-- Select the syntax node around the selection, one step out each time.
function pearline.expand_selection()
    pearuser.text.syntax_step(pearuser.tabs.shown(), "expand")
end

-- Go back to the selection before the last expand_selection, else to the first node inside.
function pearline.shrink_selection()
    pearuser.text.syntax_step(pearuser.tabs.shown(), "shrink")
end

-- Select the syntax node after the selection.
function pearline.select_next_sibling()
    pearuser.text.syntax_step(pearuser.tabs.shown(), "next_sibling")
end

-- Select the syntax node before the selection.
function pearline.select_previous_sibling()
    pearuser.text.syntax_step(pearuser.tabs.shown(), "previous_sibling")
end

-- Select inside the WHAT at the caret: function, class, parameter, comment, test, entry,
-- xml_element, or pair (the closest brackets or quotes).
function pearline.select_inside(what)
    helpers.object_select(what, "inside")
end

-- Select the whole WHAT at the caret, as select_inside names it.
function pearline.select_around(what)
    helpers.object_select(what, "around")
end

-- Keep the shown text's caret line in the middle of the view, or stop.
function pearline.toggle_caret_centered()
    local shown = pearuser.tabs.shown()
    if pearuser.text.caret_centered(shown) then pearuser.text.uncenter_caret(shown) else pearuser.text.center_caret(shown) end
end

-- Copy the selected text, or the caret's line.
function pearline.copy_text()
    local shown = pearuser.tabs.shown()
    if pearuser.text.has_selection(shown) then
        pearuser.clipboard.set(pearuser.text.selection(shown))
    else
        pearuser.clipboard.set(pearuser.text.line(shown))
    end
end

-- Cut the selected text, or the caret's line.
function pearline.cut_text()
    local shown = pearuser.tabs.shown()
    if not pearuser.text.has_selection(shown) then pearuser.text.select_line(shown) end
    pearuser.clipboard.set(pearuser.text.selection(shown))
    pearuser.text.delete_selection(shown)
end

-- Type the clipboard's text into what has the keys.
function pearline.paste()
    pearuser.clipboard.paste()
end

-- Undo the shown text tab's last change.
function pearline.undo()
    pearuser.text.undo(pearuser.tabs.shown())
end

-- Redo the shown text tab's last undone change.
function pearline.redo()
    pearuser.text.redo(pearuser.tabs.shown())
end

-- Move the caret to the next diagnostic in the shown text tab, from the last back to the first.
function pearline.next_diagnostic()
    pearuser.text.diagnostic_next(pearuser.tabs.shown())
end

-- Move the caret to the diagnostic before it in the shown text tab, from the first to the last.
function pearline.previous_diagnostic()
    pearuser.text.diagnostic_previous(pearuser.tabs.shown())
end

-- Pick a diagnostic of any file a language server reported on. Gives PATH:LINE.
function pearline.diagnostics()
    local rows = {}
    for _, each in ipairs(pearuser.language_servers.diagnostics()) do
        local label = helpers.shown_path(each.path) .. ":" .. each.line .. "  " .. each.severity .. "  " .. each.message:match("[^\n]*")
        rows[#rows + 1] = { label = label, value = each.path .. ":" .. each.line }
    end
    return pearuser.pick.row(rows)
end

-- Pick a file under FOLDER, or the workspace.
function pearline.pick(folder)
    return pearuser.pick.file(pearuser.paths.resolve(folder or pearuser.workspace.folder()))
end

-- Pick a folder under FOLDER, or the workspace.
function pearline.pick_folder(folder)
    return pearuser.pick.folder(pearuser.paths.resolve(folder or pearuser.workspace.folder()))
end

-- Find a line of a file under FOLDER, or the workspace, by its text. Gives PATH:LINE, the path
-- relative to the workspace when inside it.
function pearline.pick_grep(folder)
    local path, line = pearuser.pick.grep(pearuser.paths.resolve(folder or pearuser.workspace.folder()))
    local workspace = pearuser.workspace.folder():gsub("/+$", "") .. "/"
    if path:sub(1, #workspace) == workspace then path = path:sub(#workspace + 1) end
    return path .. ":" .. line
end

-- Pick one of the input's lines.
function pearline.pick_line()
    return pearuser.pick.line(helpers.lines(line_input()))
end

-- Copy PATHS into FOLDER, the last word; nothing is overwritten. Paths inside an archive are
-- extracted first. Gives where they are now.
function pearline.copy(...)
    return pearuser.files.copy(helpers.paths_and_folder("copy", ...))
end

-- Move PATHS into FOLDER, the last word; nothing is overwritten. Gives where they are now.
function pearline.move(...)
    return pearuser.files.move(helpers.paths_and_folder("move", ...))
end

-- Extract archives, and paths inside them, into FOLDER, the last word, made when it is not
-- there. Gives where they are now.
function pearline.extract(...)
    return pearuser.files.extract(helpers.paths_and_folder("extract", ...))
end

-- Move each PATH, or each line of the input, to the trash. Gives where they are now.
function pearline.trash(...)
    local paths = helpers.given(...)
    for index, path in ipairs(paths) do paths[index] = pearuser.paths.resolve(path) end
    return pearuser.files.trash(paths)
end

-- Move the selected entries, or the one at the cursor, to the trash. Gives where they are now.
function pearline.trash_files()
    local shown = pearuser.tabs.shown()
    local paths = pearuser.listing.selection(shown)
    if #paths == 0 then paths = { pearuser.listing.cursor(shown) } end
    return pearuser.files.trash(paths)
end

-- Rename the selected entries, or the one at the cursor, in place: every name is typed in at once,
-- each caret starting at its end, and the text view's keys act on all of them.
function pearline.rename_files()
    pearuser.listing.rename_begin(pearuser.tabs.shown())
end

-- Give each entry being renamed the name typed for it; nothing is overwritten. On a problem the
-- names stay, to fix.
function pearline.apply_rename()
    local shown = pearuser.tabs.shown()
    local paths, names = pearuser.listing.renames(shown)
    if #paths > 0 then pearuser.files.rename(paths, names) end
    pearuser.listing.rename_end(shown)
end

-- Stop renaming; no name changes.
function pearline.cancel_rename()
    pearuser.listing.rename_end(pearuser.tabs.shown())
end

-- Answer the file dialog with each PATH, or the input's lines; a relative one is in the shown
-- tab's folder.
function pearline.answer(...)
    local paths = {}
    for index, path in ipairs(helpers.given(...)) do paths[index] = pearuser.paths.resolve(path) end
    pearuser.request.answer(paths)
end

-- Close the file dialog with no answer.
function pearline.cancel_answer()
    pearuser.request.cancel()
end

-- Type in a save dialog's name row.
function pearline.type_name()
    pearuser.request.type_name()
end

-- Show the file dialog's next filter.
function pearline.next_filter()
    pearuser.request.next_filter()
end

-- Stage extract for the selection, each into a folder named as the archive without its suffix.
function pearline.stage_extract()
    local staged = {}
    for _, path in ipairs(pearline.selection()) do
        local folder = path:gsub("/+$", ""):gsub("%.[^./]+$", ""):gsub("%.tar$", "")
        staged[#staged + 1] = "extract " .. helpers.quoted(path) .. " " .. helpers.quoted(folder .. "/")
    end
    pearuser.command_line.stage(table.concat(staged, " && "))
end

-- Eject the drive at the cursor in places: unmount it, lock it, or power off a removable disk.
function pearline.eject()
    pearuser.drives.eject(pearuser.drives.at_cursor())
end

-- Bookmark each FOLDER, or the shown tab's folder, in places; one there already stays one.
function pearline.bookmark(...)
    local folders = { ... }
    if #folders == 0 then folders = { pearuser.tabs.folder(pearuser.tabs.shown()) } end
    local held = {}
    for _, folder in ipairs(pearuser.bookmarks.list()) do held[folder:gsub("/+$", "")] = true end
    for _, folder in ipairs(folders) do
        local resolved = pearuser.paths.resolve(folder)
        if not held[resolved:gsub("/+$", "")] then
            pearuser.bookmarks.add(resolved)
            held[resolved:gsub("/+$", "")] = true
        end
    end
end

-- Save the shown tab, formatted first when its language's auto-format in languages.toml says so;
-- saved anyway when formatting fails, as helix does.
function pearline.save()
    local tab = pearuser.tabs.shown()
    local formatted, problem = true, nil
    if pearuser.language_servers.formats_on_save(tab) then
        formatted, problem = pcall(pearuser.language_servers.format, tab)
    end
    local said = pearuser.tabs.save(tab)
    pearuser.say(formatted and said or said .. "; " .. problem)
end

-- Move FOLDER's bookmark to place NUMBER among the bookmarks, counted from 1.
function pearline.move_bookmark(folder, word)
    local list = pearuser.bookmarks.list()
    local resolved = pearuser.paths.resolve(folder):gsub("/+$", "")
    local from
    for index, each in ipairs(list) do
        if each:gsub("/+$", "") == resolved then from = index end
    end
    if not from then error("no bookmark of " .. folder, 0) end
    local to = math.max(1, math.min(helpers.number(word), #list))
    table.insert(list, to, table.remove(list, from))
    pearuser.bookmarks.order(list)
end

-- Take FOLDER's bookmark, or the shown tab's folder's, out of places.
function pearline.unbookmark(folder)
    pearuser.bookmarks.remove(folder and pearuser.paths.resolve(folder) or pearuser.tabs.folder(pearuser.tabs.shown()))
end

-- Pick one of the binds that count here, by its keys, its line or what it does; its line is
-- staged.
function pearline.pick_bind()
    pearuser.command_line.stage(pearuser.pick.row(pearuser.binds.rows()))
end

-- Put WORDS in the command line, for enter to run.
function pearline.stage(...)
    if select("#", ...) == 0 then error("stage takes words; type_line opens the command line empty", 0) end
    pearuser.command_line.stage(table.concat({ ... }, " "))
end

-- Open the command line empty, its history above.
function pearline.type_line()
    pearuser.command_line.type()
end

-- Type a path into the path bar; enter goes there.
function pearline.type_path()
    pearuser.path_bar.type()
end

-- Say WORDS, or the input, in the status line.
function pearline.say(...)
    pearuser.say(select("#", ...) > 0 and table.concat({ ... }, " ") or line_input())
end

-- Open your Lua over the shipped ops: each of yours in place of the shipped one of its name. A
-- save writes your file; an edit to a shipped op makes it yours.
function pearline.edit_lua()
    pearuser.overlay.open()
end

-- In the Lua overlay, use the shipped op at the caret in place of yours, or yours again.
function pearline.toggle_op()
    pearuser.overlay.toggle(pearuser.tabs.shown())
end
