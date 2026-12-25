-- pearuser's shipped ops and shorthands, after the ones both apps ship (host/pearline.lua), as
-- ../../libs/libpearline/README.md says. They make the choices; the pearuser and host tables'
-- primitives only do. Yours, in ~/.config/pearuser/pearline.lua, replace these by name, unless a
-- --IGNORE line follows yours:
--   function pearline.upper() return line_input():upper() end

-- A text tab's selected text; a listing's selected paths.
function pearline.selection()
    local shown = pearuser.tabs.shown()
    if pearuser.tabs.view(shown) == "text" then return host.text.selection(shown) end
    return pearuser.listing.selection(shown)
end

defshorthand("s", pearline.selection)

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

-- Show the KIND tab shown last. KIND is files, editor, terminal or overlay.
function pearline.show_kind(kind)
    pearuser.tabs.show(pearuser.tabs.latest(kind))
end

-- Show the workspace terminal, terminal 1.
function pearline.show_workspace_terminal()
    pearuser.tabs.show(0)
end

-- Each path given, or each line of the input, through open; PATH:LINE and PATH:LINE:COLUMN put
-- a file's caret there.
-- Open each PATH, or each line of the input; a file open already shows its tab, a folder opens
-- in the files tab shown last. PATH:LINE opens a file with the caret on LINE; PATH:LINE:COLUMN,
-- on that column of it.
function pearline.open_tab(...)
    helpers.open_each(pearuser.tabs.open, pearuser.tabs.open_at, ...)
end

-- Open each PATH, or each line of the input, as open_tab does, but a folder in a new tab.
function pearline.new_tab(...)
    helpers.open_each(pearuser.tabs.open_new, pearuser.tabs.open_at, ...)
end

-- Open a terminal tab in the workspace.
function pearline.new_terminal()
    pearuser.tabs.open_terminal(host.workspace.folder())
end

-- Close tab NUMBER, or the shown one.
function pearline.close_tab(word)
    pearuser.tabs.close(word and helpers.number(word) or pearuser.tabs.shown())
end

-- Lock the shown tab, or unlock it: an unlocked listing or terminal follows the workspace.
function pearline.lock_toggle()
    local shown = pearuser.tabs.shown()
    if pearuser.tabs.locked(shown) then pearuser.tabs.unlock(shown) else pearuser.tabs.lock(shown) end
end

-- Show the sidebar, or hide it.
function pearline.sidebar_toggle()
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
function pearline.grid_toggle()
    local folder = pearuser.tabs.folder(pearuser.tabs.shown())
    pearuser.listing.set_shape(folder, pearuser.listing.shape(folder) == "grid" and "lines" or "grid")
end

-- Show the panel right of the area, or hide it.
function pearline.preview_toggle()
    if pearuser.preview.shown() then pearuser.preview.hide() else pearuser.preview.show() end
end

-- Make the shown tab a shell in its folder.
function pearline.terminal_here()
    local shown = pearuser.tabs.shown()
    pearuser.tabs.make_terminal(shown, pearuser.tabs.folder(shown))
end

-- Make the shown tab a listing of its folder, unless it is a terminal running a job.
function pearline.listing_here()
    local shown = pearuser.tabs.shown()
    pearuser.tabs.make_listing(shown, pearuser.tabs.folder(shown))
end

-- Make FOLDER, or the shown tab's folder, the workspace: the workspace terminal cds there.
function pearline.workspace_set(folder)
    pearuser.workspace.go(folder and host.paths.resolve(folder) or pearuser.tabs.folder(pearuser.tabs.shown()))
end

-- Go to FOLDER, or the input's, in the shown pearuser.listing.
function pearline.go_to(...)
    pearuser.listing.go(pearuser.tabs.shown(), host.paths.resolve(helpers.given(...)[1]))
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
    for index, path in ipairs(paths) do paths[index] = host.paths.resolve(path) end
    pearuser.listing.select(pearuser.tabs.shown(), paths)
end

-- Every match of TEXT in the shown text selected; with no TEXT, a popup on the right over the text
-- or listing, all then each match.
function pearline.find(...)
    if select("#", ...) > 0 then return helpers.matches_select(...) end
    pearuser.find.open(pearuser.tabs.shown())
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
    for index, path in ipairs(paths) do paths[index] = host.paths.resolve(path) end
    return pearuser.files.trash(paths)
end

-- The selected entries' paths, else the cursor's entry's.
function helpers.chosen_files()
    local shown = pearuser.tabs.shown()
    local paths = pearuser.listing.selection(shown)
    if #paths == 0 then paths = { pearuser.listing.cursor(shown) } end
    return paths
end

-- Move the selected entries, or the one at the cursor, to the trash. Gives where they are now.
function pearline.trash_files()
    return pearuser.files.trash(helpers.chosen_files())
end

-- Put the selected entries, or the one at the cursor, on the clipboard, for paste_files.
function pearline.copy_files()
    local paths = helpers.chosen_files()
    pearuser.clipboard.set_files(paths)
    helpers.files_cut = nil
    host.say("to copy: " .. #paths)
end

-- Put the selected entries, or the one at the cursor, on the clipboard, for paste_files to move.
function pearline.cut_files()
    local paths = helpers.chosen_files()
    pearuser.clipboard.set_files(paths)
    helpers.files_cut = table.concat(paths, "\n")
    host.say("to move: " .. #paths)
end

-- Copy the clipboard's files into the shown folder, or move them there when they were cut here;
-- nothing is overwritten. Gives where they are now.
function pearline.paste_files()
    local folder = pearuser.tabs.folder(pearuser.tabs.shown())
    local paths = pearuser.clipboard.files()
    if table.concat(paths, "\n") ~= helpers.files_cut then return pearuser.files.copy(paths, folder) end
    local moved = pearuser.files.move(paths, folder)
    helpers.files_cut = nil
    return moved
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
    for index, path in ipairs(helpers.given(...)) do paths[index] = host.paths.resolve(path) end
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
    host.command_line.stage(table.concat(staged, " && "))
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
        local resolved = host.paths.resolve(folder)
        if not held[resolved:gsub("/+$", "")] then
            pearuser.bookmarks.add(resolved)
            held[resolved:gsub("/+$", "")] = true
        end
    end
end

-- Save the shown tab, formatted first when its language says so.
function pearline.save()
    helpers.save(pearuser.tabs.shown(), pearuser.tabs.save)
end

-- Move FOLDER's bookmark to place NUMBER among the bookmarks, counted from 1.
function pearline.move_bookmark(folder, word)
    local list = pearuser.bookmarks.list()
    local resolved = host.paths.resolve(folder):gsub("/+$", "")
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
    pearuser.bookmarks.remove(folder and host.paths.resolve(folder) or pearuser.tabs.folder(pearuser.tabs.shown()))
end

-- Type a path into the path bar; enter goes there.
function pearline.type_path()
    pearuser.path_bar.type()
end

-- Open your Lua over the shipped ops: each of yours in place of the shipped one of its name. A
-- save writes your file; an edit to a shipped op makes it yours.
function pearline.lua_edit()
    pearuser.overlay.open()
end

-- In the Lua overlay, use the shipped op at the caret in place of yours, or yours again.
function pearline.toggle_op()
    pearuser.overlay.toggle(pearuser.tabs.shown())
end
