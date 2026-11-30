-- The host's shipped Lua and the user's one file, by unit: a function the text assigns to
-- pearline.NAME, with the -- lines right above it. Lua's own parser finds them. Run once by
-- pearline_open.
local shorthands, file_replace = ...

local IGNORE = "^%s*%-%-IGNORE%s*$"
local DISABLED = "^%s*%-%-DISABLED%s*$"
local YOURS = "-- ==== yours: the rest of your pearline.lua, as it is ===="  -- the overlay's line above the user's own

local shipped_text, shipped_name, user_path
local shipped_ops, shipped_shorthands = {}, {}

local function copy(from)
    local copied = {}
    for name, value in pairs(from) do copied[name] = value end
    return copied
end

local function restore(into, from)
    for name in pairs(into) do into[name] = nil end
    for name, value in pairs(from) do into[name] = value end
end

local function lines_of(text)
    local lines = {}
    if text == "" then return lines end
    for line in (text:gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    return lines
end

-- The user's file, empty when there is none.
local function user_read()
    local file, problem, number = io.open(user_path)
    if file == nil then
        if number == 2 then return "" end
        error(problem, 0)
    end
    local text = file:read("a")
    file:close()
    return text
end

local function user_write(lines)
    assert(file_replace(user_path, table.concat(lines, "\n") .. "\n"))
end

-- text's units by name, each { first, last, text, ignored, disabled }: first and last are its
-- lines, the comments included; ignored when a --IGNORE line follows it, disabled when a
-- --DISABLED line does. text runs with its own globals, its
-- pearline a plain table and defshorthand doing nothing.
local function units_of(text)
    local recorded = {}
    local globals = setmetatable({ pearline = recorded, defshorthand = function() end }, { __index = _G })
    local chunk = assert(load(text, "=overlay", "t", globals))
    chunk()
    local lines = lines_of(text)
    local units = {}
    for name, value in pairs(recorded) do
        local info = type(value) == "function" and debug.getinfo(value, "S")
        if info and info.source == "=overlay" then
            local first = info.linedefined
            while first > 1 and lines[first - 1]:match("^%s*%-%-") and not lines[first - 1]:match(IGNORE) and lines[first - 1] ~= YOURS do
                first = first - 1
            end
            units[name] = {
                first = first,
                last = info.lastlinedefined,
                text = table.concat(lines, "\n", first, info.lastlinedefined),
                ignored = (lines[info.lastlinedefined + 1] or ""):match(IGNORE) ~= nil,
                disabled = (lines[info.lastlinedefined + 1] or ""):match(DISABLED) ~= nil,
            }
        end
    end
    return units
end

-- The units as { name, unit }, in file order; walked backwards, replacing one keeps the lines
-- above it in place.
local function in_order(units)
    local sorted = {}
    for name, unit in pairs(units) do sorted[#sorted + 1] = { name = name, unit = unit } end
    table.sort(sorted, function(first, second) return first.unit.first < second.unit.first end)
    return sorted
end

local function replace(lines, first, last, text)
    for _ = first, last do table.remove(lines, first) end
    for index, line in ipairs(text and lines_of(text) or {}) do table.insert(lines, first + index - 1, line) end
end

-- After a blank line.
local function append(lines, text)
    if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
    for _, line in ipairs(lines_of(text)) do lines[#lines + 1] = line end
end

-- A shipped op with a --DISABLED line after it is left out until the user's file has its own.
local function ship(text, name)
    shipped_text, shipped_name = text, name
    assert(load(text, name, "t"))()
    for unit_name, unit in pairs(units_of(text)) do
        if unit.disabled then pearline[unit_name] = nil end
    end
    shipped_ops, shipped_shorthands = copy(pearline), copy(shorthands)
end

-- What to tell the user: problems, and the shipped names the file replaces.
local function user_load(path)
    user_path = path
    restore(pearline, shipped_ops)
    restore(shorthands, shipped_shorthands)
    local told = {}
    local read, text = pcall(user_read)
    if not read then return { text } end
    local source = "@" .. path
    local chunk, problem = load(text, source, "t")
    if chunk == nil then return { problem } end
    local ran, run_problem = pcall(chunk)
    if not ran then told[#told + 1] = tostring(run_problem) end
    local lines = lines_of(text)
    local replaced = {}
    for _, pair in ipairs({ { pearline, shipped_ops, "" }, { shorthands, shipped_shorthands, "%" } }) do
        local now, before, prefix = pair[1], pair[2], pair[3]
        for name, value in pairs(now) do
            local info = value ~= before[name] and type(value) == "function" and debug.getinfo(value, "S")
            if info and info.source == source and (lines[info.lastlinedefined + 1] or ""):match(IGNORE) then
                now[name] = before[name]
            end
        end
        for name, value in pairs(before) do
            if now[name] ~= value then replaced[#replaced + 1] = prefix .. name end
        end
    end
    table.sort(replaced)
    if #replaced > 0 then told[#told + 1] = "your Lua replaces pearline's " .. table.concat(replaced, " ") end
    return told
end

-- Why the user's file cannot be cut into units; nil when it can.
local function user_broken()
    local read, text = pcall(user_read)
    if not read then return text end
    local chunk, problem = load(text, "@" .. user_path, "t")
    if chunk == nil then return "syntax error, please fix: " .. problem end
    local cut, cut_problem = pcall(units_of, text)
    if not cut then return "error when run, please fix: " .. tostring(cut_problem) end
end

-- The shipped Lua with each of the user's units in place of the shipped one of its name; below the
-- YOURS line, the rest of the user's file as it is.
local function overlay()
    local user_text = user_read()
    local mine = units_of(user_text)
    local shipped_units = units_of(shipped_text)
    local lines = lines_of(shipped_text)
    local sorted = in_order(shipped_units)
    for index = #sorted, 1, -1 do
        local each, unit = sorted[index], mine[sorted[index].name]
        if unit and not unit.ignored then replace(lines, each.unit.first, each.unit.last, unit.text) end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = YOURS
    local rest = lines_of(user_text)
    sorted = in_order(mine)
    for index = #sorted, 1, -1 do
        local each = sorted[index]
        if shipped_units[each.name] then replace(rest, each.unit.first, each.unit.last + (each.unit.ignored and 1 or 0), nil) end
    end
    for _, line in ipairs(rest) do lines[#lines + 1] = line end
    return table.concat(lines, "\n")
end

-- text's lines that no unit holds, blank ones left out, each { number, line }.
local function outside_units(text)
    local inside = {}
    for _, unit in pairs(units_of(text)) do
        for number = unit.first, unit.last do inside[number] = true end
    end
    local outside = {}
    for number, line in ipairs(lines_of(text)) do
        if not inside[number] and line:match("%S") then outside[#outside + 1] = { number = number, line = line } end
    end
    return outside
end

-- An error when above, the overlay's shipped part, changed a line outside the units.
local function outside_kept(above)
    local now, before = outside_units(above), outside_units(shipped_text)
    for index = 1, math.max(#now, #before) do
        if now[index] == nil or before[index] == nil or now[index].line ~= before[index].line then
            error("line " .. (now[index] or before[index]).number .. " is shipped and outside the ops: above the line " .. YOURS .. " only an op, a function given to pearline.NAME with the -- lines right above it, is saved", 0)
        end
    end
end

-- text is an edited overlay. Above the YOURS line, a unit that differs from the shipped one of its
-- name is the user's; one of the user's that is gone or as shipped there is taken out, so the
-- shipped one is back, unless the shipped one is --DISABLED: the user's copy is what enables it. Below it is the rest of the user's file. The shipped Lua is never changed.
local function save(text)
    local lines = lines_of(text)
    local at
    for number, line in ipairs(lines) do
        if line == YOURS and at then error("the line " .. YOURS .. " is there twice", 0) end
        if line == YOURS then at = number end
    end
    if at == nil then error("the line " .. YOURS .. " is gone: put it back above your own Lua", 0) end
    local above, below = table.concat(lines, "\n", 1, at - 1), {}
    for number = at + 1, #lines do below[#below + 1] = lines[number] end
    local _, problem = load(string.rep("\n", at) .. table.concat(below, "\n"), "=overlay", "t")
    if problem then error(problem, 0) end
    local edited = units_of(above)
    local shipped_units = units_of(shipped_text)
    local mine = units_of(user_read())
    outside_kept(above)
    for name in pairs(units_of(table.concat(below, "\n"))) do
        if shipped_units[name] then error("pearline." .. name .. " is shipped: edit it above the line " .. YOURS, 0) end
    end
    for name in pairs(shipped_units) do
        if edited[name] == nil and (mine[name] == nil or mine[name].ignored) then
            error("pearline." .. name .. " is shipped: it can be replaced, not taken out", 0)
        end
    end
    for _, each in ipairs(in_order(shipped_units)) do
        local now, unit = edited[each.name], mine[each.name]
        if now and (now.text ~= each.unit.text or (each.unit.disabled and unit and not unit.ignored)) then
            append(below, now.text)
        elseif now and unit and unit.ignored then
            append(below, unit.text .. "\n--IGNORE")
        end
    end
    for _, each in ipairs(in_order(edited)) do
        if shipped_units[each.name] == nil then append(below, each.unit.text) end
    end
    if table.concat(below, "\n") ~= table.concat(lines_of(user_read()), "\n") then user_write(below) end
end

-- The unit at line of text, an unsaved overlay, goes between the user's and the shipped one; a
-- --DISABLED shipped one the user has none of is copied into the user's file, which enables it.
local function toggle(text, line)
    if text:gsub("\n*$", "") ~= overlay():gsub("\n*$", "") then error("save first", 0) end
    local name
    for each, unit in pairs(units_of(text)) do
        if line >= unit.first and line <= unit.last then name = each end
    end
    if name == nil then error("no op is at line " .. line, 0) end
    local unit = units_of(user_read())[name]
    local lines = lines_of(user_read())
    local shipped_unit = units_of(shipped_text)[name]
    if unit == nil and shipped_unit and shipped_unit.disabled then
        append(lines, shipped_unit.text)
        user_write(lines)
        return
    end
    if unit == nil then error(name .. " is shipped only; edit it to make it yours", 0) end
    if unit.ignored then
        table.remove(lines, unit.last + 1)
    else
        table.insert(lines, unit.last + 1, "--IGNORE")
    end
    user_write(lines)
end

return { ship = ship, user_load = user_load, user_broken = user_broken, overlay = overlay, save = save, toggle = toggle }
