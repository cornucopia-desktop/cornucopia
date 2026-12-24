-- pome's ops, after the host's.

-- Save the shown document, formatted first when its language says so.
function pearline.save()
    helpers.save(host.shown(), pome.text.save)
end

-- Show the editor, files or the terminal, each as it was left.
function pearline.show_kind(view)
    pome.views.show(view)
end

-- In files: the folder above, its caret on the folder left.
function pearline.files_up() pome.files.op("up") end
-- In files: the folder read again, typed names, new rows and trash marks dropped.
function pearline.files_reload() pome.files.op("reload") end
-- In files: what git ignores shown, or left out again.
function pearline.ignored_toggle() pome.files.op("ignored") end
-- In files: a new row under the caret's, made on save, a name ending in / a folder; nothing while
-- the caret is inside a name, short of its end.
function pearline.new_entry() pome.files.op("new") end
-- In files: open the entry on the caret's line, a folder here; a line with none does nothing, as
-- a line break would split the listing.
function pearline.files_enter()
    local target = pome.links.at_caret()
    if target then helpers.follow(target, "path") end
end

-- In files: the terminal to the folder on the caret's row, or the file's folder.
function pearline.cd_terminal() pome.files.op("cd") end
-- In files: the caret to the end of the name a row up, or down, as oket moves it.
function pearline.row_up() pome.files.op("row_up") end
function pearline.row_down() pome.files.op("row_down") end
-- In files: the caret's row marked to go to the trash on save, or unmarked.
function pearline.trash_toggle() pome.files.op("trash") end

-- Every match of TEXT in the shown document selected; with no TEXT, a popup on the right, all then
-- each match.
function pearline.find(...)
    if select("#", ...) > 0 then return helpers.matches_select(...) end
    pome.find.open(host.shown())
end

-- The shown text's selected text; in files, the selected entries' paths.
function pearline.selection()
    return pome.files.selection() or host.text.selection(host.shown())
end

defshorthand("s", pearline.selection)

-- Show each PATH, or each line of the input; PATH:LINE and PATH:LINE:COLUMN put the caret there.
function pearline.open(...)
    helpers.open_each(pome.documents.open, pome.documents.open_at, ...)
end

-- Where the shown document was before it was shown.
function pearline.back()
    if not pome.history.back() then host.say("nothing to go back to") end
end

function pearline.forward()
    if not pome.history.forward() then host.say("nothing to go forward to") end
end

-- (hole pome-url-follow :tags pome :sev gap) URLs light up when scrubbing links but following one does nothing; it should open through xdg-open.
function helpers.follow(target, kind)
    if kind == "url" then
        host.say("a URL does nothing yet")
    else
        pearline.open(target)
    end
end

-- Follow the lit link, else the one under the caret. A lit link followed closes the command line,
-- as one lit while it is open is the pane's.
function pearline.follow_link()
    local target, kind = pome.links.lit()
    local lit = target ~= nil
    if not lit then target, kind = pome.links.at_caret() end
    if not target then
        host.say("no link here")
        return
    end
    if lit then host.command_line.clear() end
    helpers.follow(target, kind)
end

-- Follow the shown run's next result: the leftmost link on its next row with one (grep's,
-- a build's, references'). The command line closes.
function pearline.next_result()
    helpers.result(1)
end

-- Follow the shown run's previous result.
function pearline.previous_result()
    helpers.result(-1)
end

function helpers.result(step)
    local target, kind = pome.pane.next(step)
    if not target then
        host.say("no more results")
        return
    end
    host.command_line.clear()
    helpers.follow(target, kind)
end

-- Follow the link under the caret, else a new line.
function pearline.enter()
    local target, kind = pome.links.at_caret()
    if target then
        helpers.follow(target, kind)
    else
        pearline.new_line()
    end
end

-- The lines holding PATTERN under FOLDER, or the shown view's folder, as rg finds them: one
-- PATH:LINE:COLUMN:TEXT each, so each is a link in the pane. Case counts once PATTERN has a capital.
function pearline.grep(pattern, folder)
    if not pattern then error("grep takes a pattern, then a folder", 0) end
    local found, problem = pcall(host.programs.run, "rg", "--vimgrep", "--smart-case", "--max-columns", "300", "--", pattern, folder or ".")
    if not found then error(problem:match("exited 1$") and "nothing holds " .. pattern or problem, 0) end
    return problem
end

-- The files and folders under FOLDER, or the shown view's folder, whose names hold PATTERN, as fd
-- finds them; all of them with no PATTERN.
function pearline.files(pattern, folder)
    local found = host.programs.run("fd", "--color", "never", "--", pattern or "", folder or ".")
    if found == "" then error("no name holds " .. (pattern or ""), 0) end
    return found
end

-- Every reference to the name at the caret, from the shown text's language servers, one
-- PATH:LINE:COLUMN each.
function pearline.references_at_caret()
    return helpers.places_listed(host.language_servers.references(host.shown()), "no references found")
end

-- The workspace symbols named NAME, from the shown text's language servers, one PATH:LINE:COLUMN
-- each.
function pearline.symbols(name)
    if not name then error("symbols takes a name", 0) end
    return helpers.places_listed(host.language_servers.symbols(host.shown(), name), "no symbol named " .. name)
end

-- Every diagnostic a language server reported, one PATH:LINE  SEVERITY  MESSAGE each, in place of
-- the host's picker.
function pearline.diagnostics()
    local rows = {}
    for _, each in ipairs(host.language_servers.diagnostics()) do
        rows[#rows + 1] = each.path .. ":" .. each.line .. "  " .. each.severity .. "  " .. each.message:match("[^\n]*")
    end
    if #rows == 0 then error("no diagnostics", 0) end
    return table.concat(rows, "\n")
end

-- PLACES one a line; NONE as the problem when there are none. Paths stay whole: the pane reads a
-- relative one from where the line ran.
function helpers.places_listed(places, none)
    if #places == 0 then error(none, 0) end
    return table.concat(places, "\n")
end
