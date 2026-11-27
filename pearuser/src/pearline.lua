-- pearline's shipped functions. A block is called with the value and then the step's other
-- words, and gives back a string; a gate gives back a boolean. Yours, in
-- ~/.config/pearuser/lua/, replace these by name:
--   function pearline.upper(value) return value:upper() end

pearline["not"] = function(value)
    if value == "true" then return "false" end
    if value == "false" then return "true" end
    error(string.format("not takes true or false, not %q", value))
end

-- The programs' own, without starting one.
function pearline.cat(value)
    return value
end

local ESCAPES = { n = "\n", t = "\t", ["\\"] = "\\" }

function pearline.printf(value, format, ...)
    format = format:gsub("\\(.)", function(escaped) return ESCAPES[escaped] or "\\" .. escaped end)
    return string.format(format, ...)
end

-- The folder a path sits in.
function pearline.parent(value)
    local parent = value:gsub("/+$", ""):match("^(.*)/[^/]*$")
    if parent == nil then error("no folder above " .. value) end
    return parent == "" and "/" or parent
end
