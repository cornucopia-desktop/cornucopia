-- The host's shipped Lua and the user's one file, by unit: a function the text assigns to
-- pearline.NAME, with the -- lines right above it. Lua's own parser finds them. Run once by
-- pearline_open.
local shorthands = ...

local IGNORE = "^%s*%-%-IGNORE%s*$"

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
    local file = assert(io.open(user_path, "w"))
    file:write(table.concat(lines, "\n"), "\n")
    file:close()
end

-- text's units by name, each { first, last, text, ignored }: first and last are its lines, the
-- comments included; ignored when a --IGNORE line follows it. text runs with its own globals, its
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
            while first > 1 and lines[first - 1]:match("^%s*%-%-") and not lines[first - 1]:match(IGNORE) do
                first = first - 1
            end
            units[name] = {
                first = first,
                last = info.lastlinedefined,
                text = table.concat(lines, "\n", first, info.lastlinedefined),
                ignored = (lines[info.lastlinedefined + 1] or ""):match(IGNORE) ~= nil,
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

local function ship(text, name)
    shipped_text, shipped_name = text, name
    assert(load(text, name, "t"))()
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

-- The shipped Lua with each of the user's units in place of the shipped one of its name, then
-- the user's own.
local function overlay()
    local mine = units_of(user_read())
    local lines = lines_of(shipped_text)
    local shipped_units = units_of(shipped_text)
    local sorted = in_order(shipped_units)
    for index = #sorted, 1, -1 do
        local each, unit = sorted[index], mine[sorted[index].name]
        if unit and not unit.ignored then replace(lines, each.unit.first, each.unit.last, unit.text) end
    end
    for _, each in ipairs(in_order(mine)) do
        if shipped_units[each.name] == nil and not each.unit.ignored then
            table.insert(lines, #lines + 1, "")
            for _, line in ipairs(lines_of(each.unit.text)) do lines[#lines + 1] = line end
        end
    end
    return table.concat(lines, "\n")
end

-- text is an edited overlay. A unit that differs from the shipped one of its name is written into
-- the user's file; one of the user's that text has no more is taken out, so the shipped one is
-- back. The shipped Lua is never changed.
local function save(text)
    local edited = units_of(text)
    local shipped_units = units_of(shipped_text)
    local user_text = user_read()
    local mine = units_of(user_text)
    local lines = lines_of(user_text)
    local added = {}
    local sorted = in_order(mine)
    for index = #sorted, 1, -1 do
        local name, unit = sorted[index].name, sorted[index].unit
        local now = edited[name]
        if not unit.ignored and now == nil then
            replace(lines, unit.first, unit.last, nil)
        elseif not unit.ignored and now.text ~= unit.text then
            replace(lines, unit.first, unit.last, now.text)
        elseif unit.ignored and now and (shipped_units[name] == nil or now.text ~= shipped_units[name].text) then
            replace(lines, unit.first, unit.last + 1, now.text)
        end
    end
    for name, unit in pairs(edited) do
        local base = shipped_units[name]
        if mine[name] == nil and (base == nil or base.text ~= unit.text) then added[#added + 1] = unit end
    end
    table.sort(added, function(first, second) return first.first < second.first end)
    for _, unit in ipairs(added) do
        if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
        for _, line in ipairs(lines_of(unit.text)) do lines[#lines + 1] = line end
    end
    user_write(lines)
end

-- The unit at line of text, an unsaved overlay, goes between the user's and the shipped one.
local function toggle(text, line)
    if text:gsub("\n*$", "") ~= overlay():gsub("\n*$", "") then error("save first", 0) end
    local name
    for each, unit in pairs(units_of(text)) do
        if line >= unit.first and line <= unit.last then name = each end
    end
    if name == nil then error("no op is at line " .. line, 0) end
    local unit = units_of(user_read())[name]
    if unit == nil then error(name .. " is shipped only; edit it to make it yours", 0) end
    local lines = lines_of(user_read())
    if unit.ignored then
        table.remove(lines, unit.last + 1)
    else
        table.insert(lines, unit.last + 1, "--IGNORE")
    end
    user_write(lines)
end

return { ship = ship, user_load = user_load, user_broken = user_broken, overlay = overlay, save = save, toggle = toggle }
