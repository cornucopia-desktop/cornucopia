-- cornucopia's battery: percent and state of all of the machine's batteries together, by upower. A machine
-- with none has no battery fact, so the bar shows nothing.
source { name = "battery", exec = "upower -i /org/freedesktop/UPower/devices/DisplayDevice", every = 10000,
         retains = "battery" }

local supply, state, shown = false, "", false

-- upower gives power supply, then state, then percentage
function feed(line)
	local key, value = line:match("^%s*([%a ]-):%s+(.-)%s*$")
	if key == "power supply" then
		supply = value == "yes"
		if shown and not supply then
			k.delete("battery")
			shown = false
		end
	elseif key == "state" then
		state = value
	elseif key == "percentage" and supply then
		local percent = tonumber((value:gsub("%%", "")))
		if not percent then return end
		k.retain("battery", ("percent=%d"):format(math.floor(percent + 0.5)), "state=" .. state)
		shown = true
	end
end
