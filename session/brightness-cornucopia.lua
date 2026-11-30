-- cornucopia's brightness, by cornucopia-brightness: a laptop panel through logind, a monitor's own over DDC/CI,
-- and any other dimmed by oranger, as oranger/dim. brightness/MONITOR for each it sets itself.
-- every: cornucopia-brightness runs until kippsrv stops; this starts it again if it ends.
source { name = "brightness", exec = "cornucopia-brightness", every = 2000, retains = "brightness/*",
         takes = "brightness/request" }

local function split(line)
	local fields = {}
	for field in line:gmatch("[^\t]+") do fields[#fields + 1] = field end
	return fields
end

-- brightness/request monitor=NAME action=set percent=N, or action=step by=N
function request(message)
	local payload = message.payload
	if not (payload.monitor and payload.monitor:match("^[%w-]+$")) then
		return nil, "badarg", "monitor= names a monitor, like eDP-1"
	end
	local key = ({set = "percent", step = "by"})[payload.action]
	if not key then return nil, "badarg", "action= is set or step" end
	local number = payload[key]
	if not (number and number:match("^[+-]?%d+$")) then
		return nil, "badarg", key .. "= takes a whole number"
	end
	return ("%s\t%s\t%d\n"):format(payload.monitor, payload.action, tonumber(number))
end

function feed(line)
	local fields = split(line)
	if #fields ~= 4 then return end
	if fields[1] == "level" then
		k.retain("brightness/" .. fields[2], "kind=" .. fields[3], "percent=" .. fields[4])
	elseif fields[1] == "dim" then
		local key = fields[3] == "set" and "percent=" or "by="
		k.publish("oranger/dim", "monitor=" .. fields[2], "action=" .. fields[3], key .. fields[4])
	end
end
