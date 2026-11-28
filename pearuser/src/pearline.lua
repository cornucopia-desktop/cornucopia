-- (hole shipped-ops :tags lines :needs (lua-api lua-api-waiting) :sev gap) these are blocks on a value, not ops on pearuser's state.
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

-- value put in place of the %s in text: cursor |format 'at %s'| status
function pearline.format(value, text)
    return (text:gsub("%%s", function() return value end))
end

-- A path without its archive suffix, a.tar.gz's too: the folder it would extract to.
function pearline.unpacked(value)
    local path = value:gsub("/+$", ""):gsub("%.[^./]+$", "")
    return (path:gsub("%.tar$", ""))
end

-- The folder a path sits in.
function pearline.parent(value)
    local parent = value:gsub("/+$", ""):match("^(.*)/[^/]*$")
    if parent == nil then error("no folder above " .. value) end
    return parent == "" and "/" or parent
end
