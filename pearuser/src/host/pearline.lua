-- The ops and shorthands both apps ship, before each app's own: texts, language servers, picks,
-- the clipboard and paths, through the global host's primitives. host.shown() is the number of
-- what the app shows. Yours replace these by name, as libpearline's README says.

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
    local workspace = host.workspace.folder():gsub("/+$", "") .. "/"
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
    return host.pick.row(rows)
end

function helpers.object_select(what, part)
    if not host.text.select_object(host.shown(), what, part) then
        host.say("no " .. what .. " to select")
    end
end

-- Saves text NUMBER with SAVE, formatted first when its language's auto-format in languages.toml
-- says so; saved anyway when formatting fails, as helix does.
function helpers.save(number, save)
    local formatted, problem = true, nil
    if host.language_servers.formats_on_save(number) then
        formatted, problem = pcall(host.language_servers.format, number)
    end
    local said = save(number)
    host.say(formatted and said or said .. "; " .. problem)
end

-- Each PATH, or each line of the input, with OPEN; PATH:LINE and PATH:LINE:COLUMN with OPEN_AT.
function helpers.open_each(open, open_at, ...)
    for _, path in ipairs(helpers.given(...)) do
        local resolved = host.paths.resolve(path)
        local file, line, column = resolved:match("^(.*):(%d+):(%d+)$")
        if not file then file, line = resolved:match("^(.*):(%d+)$") end
        if file and not host.paths.exists(resolved) then
            open_at(file, helpers.number(line), column and helpers.number(column) or 1)
        else
            open(resolved)
        end
    end
end

-- The paths, and the folder they go to: the last word.
function helpers.paths_and_folder(name, ...)
    local words = { ... }
    if #words < 2 then error(name .. " takes paths, then a folder", 0) end
    local folder = table.remove(words)
    for index, path in ipairs(words) do words[index] = host.paths.resolve(path) end
    return words, host.paths.resolve(folder)
end

-- The workspace: the workspace terminal's folder.
function pearline.workspace()
    return host.workspace.folder()
end

defshorthand("w", pearline.workspace)

-- Put TEXT, else the input, in place of each selection, or at each caret: find foo && put bar,
-- selection | sort | put.
function pearline.put(...)
    local value = select("#", ...) > 0 and table.concat({...}, " ") or line_input()
    host.text.replace_selection(host.shown(), value)
end

-- Every match of REGEX in the shown text selected: match '\bfoo\(' && put bar(.
function pearline.match(regex)
    host.text.select_regex(host.shown(), regex)
end

-- The shown text's file.
function pearline.shown_file()
    return host.paths.shown_file() or error("no file is shown", 0)
end

-- The shown text's folder, or its file's; else where lines run.
function pearline.shown_folder()
    return host.paths.shown_folder()
end

-- The shown text's caret line, from 1.
function pearline.caret_line()
    return tostring(host.text.caret_line(host.shown()))
end

defshorthand("f", pearline.shown_file)
defshorthand("d", pearline.shown_folder)
defshorthand("l", pearline.caret_line)

-- Every match of TEXT in the shown text selected.
function helpers.matches_select(...)
    local query = table.concat({...}, " ")
    if not host.text.select_matches(host.shown(), query) then error(query .. " is not found", 0) end
end

-- Move the caret to WHERE: left, right, up, down, word_previous, word_next, paragraph_previous,
-- paragraph_next, line_start, line_end, page_up, page_down, text_start or text_end.
function pearline.move_caret(where)
    host.text.move(host.shown(), where)
end

-- Extend the selection to WHERE, as move_caret names it.
function pearline.extend_selection(where)
    host.text.extend(host.shown(), where)
end

-- Delete the selection, or from the caret to WHERE, as move_caret names it.
function pearline.delete_to(where)
    host.text.delete(host.shown(), where)
end

-- Start a new line, indented as the caret's.
function pearline.new_line()
    host.text.new_line(host.shown())
end

-- Put a tab in place of the selection, or at the caret.
function pearline.insert_tab()
    host.text.replace_selection(host.shown(), "\t")
end

-- Indent the selected lines; with nothing selected, put an indent unit at the caret, as (text
-- :indent) in the app's conf sets it.
function pearline.indent_or_insert_indent()
    local shown = host.shown()
    if host.text.has_selection(shown) then
        host.text.indent(shown)
    else
        host.text.insert_indent(shown)
    end
end

-- Indent the lines the selection or caret is on by one unit.
function pearline.indent_lines()
    host.text.indent(host.shown())
end

-- Take one indent unit off the lines the selection or caret is on.
function pearline.dedent_lines()
    host.text.dedent(host.shown())
end

-- Comment the lines the selection or caret is on, or uncomment them when they all are, in the
-- language at the caret.
function pearline.toggle_comment()
    host.text.comment_toggle(host.shown())
end

-- Move the lines the selection or caret is on one line in DIRECTION: up or down.
function pearline.move_lines(direction)
    host.text.move_lines(host.shown(), direction)
end

-- Copy the lines the selection or caret is on, in DIRECTION: up or down. Down, the caret goes
-- onto the copy; up, it stays on the copy above.
function pearline.duplicate_lines(direction)
    host.text.duplicate_lines(host.shown(), direction)
end

-- Drop the selection, keeping one caret where it ends.
function pearline.collapse_selection()
    host.text.collapse(host.shown())
end

-- The definition of the name at the caret, from the shown text's language servers, as
-- PATH:LINE:COLUMN; of more than one, the one picked.
function pearline.caret_word_definition()
    local places = host.language_servers.definition(host.shown())
    if #places == 0 then error("no definition found", 0) end
    if #places == 1 then return places[1] end
    return helpers.place_pick(places)
end

-- Format the shown text with languages.toml's formatter, else its language servers; one undo step.
function pearline.format()
    if not host.language_servers.format(host.shown()) then
        error("nothing formats this text", 0)
    end
end

-- Rename the word at the shown text's caret to NEW wherever its language servers find it. The
-- lines it changes are listed first; ctrl+enter applies them, escape changes nothing.
function pearline.rename_caret_word(new)
    host.say(host.language_servers.rename(host.shown(), new))
end

-- Rename OLD to NEW wherever the shown text's language servers find it, the caret left alone:
-- OLD is found by its exact name among their workspace symbols, picked when there are several.
function pearline.rename_symbol(old, new)
    local tab = host.shown()
    local places = host.language_servers.symbols(tab, old)
    if #places == 0 then error("no symbol named " .. old, 0) end
    local place = #places == 1 and places[1] or helpers.place_pick(places)
    local path, line, column = place:match("^(.*):(%d+):(%d+)$")
    host.say(host.language_servers.rename_at(tab, path, helpers.number(line), helpers.number(column), new))
end
--DISABLED

-- A reference to the name at the caret, picked, as PATH:LINE:COLUMN; its declaration is one.
function pearline.caret_word_references()
    local places = host.language_servers.references(host.shown())
    if #places == 0 then error("no references found", 0) end
    return helpers.place_pick(places)
end

-- Open a completion list at the caret, from the shown text's language servers.
function pearline.complete()
    host.text.complete(host.shown())
end

-- Select the whole text.
function pearline.select_all()
    host.text.select_all(host.shown())
end

-- Select the caret's line.
function pearline.select_line()
    host.text.select_line(host.shown())
end

-- Select the syntax node around the selection, one step out each time.
function pearline.expand_selection()
    host.text.syntax_step(host.shown(), "expand")
end

-- Go back to the selection before the last expand_selection, else to the first node inside.
function pearline.shrink_selection()
    host.text.syntax_step(host.shown(), "shrink")
end

-- Select the syntax node after the selection.
function pearline.select_next_sibling()
    host.text.syntax_step(host.shown(), "next_sibling")
end

-- Select the syntax node before the selection.
function pearline.select_previous_sibling()
    host.text.syntax_step(host.shown(), "previous_sibling")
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
    local shown = host.shown()
    if host.text.caret_centered(shown) then host.text.uncenter_caret(shown) else host.text.center_caret(shown) end
end

-- Copy the selected text, or the caret's line.
function pearline.copy_text()
    local shown = host.shown()
    if host.text.has_selection(shown) then
        host.clipboard.set(host.text.selection(shown))
    else
        host.clipboard.set(host.text.line(shown))
    end
end

-- Cut the selected text, or the caret's line.
function pearline.cut_text()
    local shown = host.shown()
    if not host.text.has_selection(shown) then host.text.select_line(shown) end
    host.clipboard.set(host.text.selection(shown))
    host.text.delete_selection(shown)
end

-- Type the clipboard's text into what has the keys.
function pearline.paste()
    host.clipboard.paste()
end

-- Undo the shown text tab's last change.
function pearline.undo()
    host.text.undo(host.shown())
end

-- Redo the shown text tab's last undone change.
function pearline.redo()
    host.text.redo(host.shown())
end

-- Move the caret to the next diagnostic in the shown text tab, from the last back to the first.
function pearline.next_diagnostic()
    host.text.diagnostic_next(host.shown())
end

-- Move the caret to the diagnostic before it in the shown text tab, from the first to the last.
function pearline.previous_diagnostic()
    host.text.diagnostic_previous(host.shown())
end

-- Pick a diagnostic of any file a language server reported on. Gives PATH:LINE.
function pearline.diagnostics()
    local rows = {}
    for _, each in ipairs(host.language_servers.diagnostics()) do
        local label = helpers.shown_path(each.path) .. ":" .. each.line .. "  " .. each.severity .. "  " .. each.message:match("[^\n]*")
        rows[#rows + 1] = { label = label, value = each.path .. ":" .. each.line }
    end
    return host.pick.row(rows)
end

-- Pick a file under FOLDER, or the workspace.
function pearline.pick(folder)
    return host.pick.file(host.paths.resolve(folder or host.workspace.folder()))
end

-- Pick a folder under FOLDER, or the workspace.
function pearline.pick_folder(folder)
    return host.pick.folder(host.paths.resolve(folder or host.workspace.folder()))
end

-- Find a line of a file under FOLDER, or the workspace, by its text. Gives PATH:LINE, the path
-- relative to the workspace when inside it.
function pearline.pick_grep(folder)
    local path, line = host.pick.grep(host.paths.resolve(folder or host.workspace.folder()))
    local workspace = host.workspace.folder():gsub("/+$", "") .. "/"
    if path:sub(1, #workspace) == workspace then path = path:sub(#workspace + 1) end
    return path .. ":" .. line
end

-- Pick one of the input's lines.
function pearline.pick_line()
    return host.pick.line(helpers.lines(line_input()))
end

-- Show every language helix knows, a * on those whose grammar is built: type to filter, enter
-- builds one, and texts of it are colored.
function pearline.show_grammars()
    host.grammars.open()
end

-- Say WORDS, or the input, in the status line.
function pearline.say(...)
    host.say(select("#", ...) > 0 and table.concat({ ... }, " ") or line_input())
end

-- Stage rename_caret_word, for the new name to follow.
function pearline.stage_rename()
    host.command_line.stage("rename_caret_word")
end

-- Pick one of the binds that count here, by its keys, its line or what it does; its line is
-- staged.
function pearline.pick_bind()
    host.command_line.stage(host.pick.row(host.binds.rows()))
end

-- Put WORDS in the command line, for enter to run.
function pearline.stage(...)
    if select("#", ...) == 0 then error("stage takes words; type_line opens the command line empty", 0) end
    host.command_line.stage(table.concat({ ... }, " "))
end

-- Open the command line empty, its history above.
function pearline.type_line()
    host.command_line.type()
end
