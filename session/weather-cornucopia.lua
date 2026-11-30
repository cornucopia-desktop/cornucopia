-- cornucopia's weather from cornucopia-weather: weather/now, and weather/day/1 to 3 for the days after today.
-- cornucopia-session writes this file at each start and formjecter puts global.conf's (weather :place
-- :units) into the two lines below.
local place = "ip"
local units = "ip"

source { name = "weather", exec = ("cornucopia-weather '%s' '%s'"):format(place, units), every = 900000,
         retains = "weather/*" }

-- WMO codes, as Open-Meteo gives them: Nerd Font glyphs by day and by night, and words. Drizzle
-- and showers draw as rain.
local clear    = {"\u{e30d}", "\u{e32b}"}
local cloudy   = {"\u{e302}", "\u{e32e}"}
local overcast = {"\u{e33d}", "\u{e33d}"}
local fog      = {"\u{e313}", "\u{e346}"}
local rain     = {"\u{e318}", "\u{e318}"}
local snow     = {"\u{e31a}", "\u{e31a}"}
local storm    = {"\u{e31d}", "\u{e31d}"}
local unknown  = {{"\u{e374}", "\u{e374}"}, "unknown"}

local skies = {
	[0] = {clear, "clear"},
	[1] = {cloudy, "mainly clear"}, [2] = {cloudy, "partly cloudy"}, [3] = {overcast, "overcast"},
	[45] = {fog, "fog"}, [48] = {fog, "freezing fog"},
	[51] = {rain, "light drizzle"}, [53] = {rain, "drizzle"}, [55] = {rain, "heavy drizzle"},
	[56] = {rain, "freezing drizzle"}, [57] = {rain, "freezing drizzle"},
	[61] = {rain, "light rain"}, [63] = {rain, "rain"}, [65] = {rain, "heavy rain"},
	[66] = {rain, "freezing rain"}, [67] = {rain, "freezing rain"},
	[71] = {snow, "light snow"}, [73] = {snow, "snow"}, [75] = {snow, "heavy snow"},
	[77] = {snow, "snow grains"},
	[80] = {rain, "showers"}, [81] = {rain, "showers"}, [82] = {rain, "heavy showers"},
	[85] = {snow, "snow showers"}, [86] = {snow, "snow showers"},
	[95] = {storm, "thunderstorm"}, [96] = {storm, "thunderstorm and hail"},
	[99] = {storm, "thunderstorm and hail"},
}

local function sky(code, night)
	local entry = skies[tonumber(code)] or unknown
	return "code=" .. code, "words=" .. entry[2], "glyph=" .. entry[1][night and 2 or 1]
end

local function split(line, separator)
	local fields = {}
	for field in (line .. separator):gmatch("(.-)" .. separator) do
		fields[#fields + 1] = field
	end
	return fields
end

local function whole(text)
	local number = tonumber(text)
	return number and ("%d"):format(math.floor(number + 0.5)) or text
end

-- One run: the place line, then CSV sections, each a header naming its columns over its rows.
local name, degrees, speed, columns, day = "", "", "", {}, 0

function feed(line)
	if line == "" then return end
	local fields = split(line, "\t")
	if fields[1] == "place" then
		name, degrees, speed, day = fields[2], fields[3], fields[4], 0
		return
	end
	fields = split(line, ",")
	if fields[1]:match("^%a") then
		columns = {}
		for index, column in ipairs(fields) do
			columns[(column:gsub(" %(.*%)$", ""))] = index
		end
		return
	end
	local function value(column) return fields[columns[column]] or "" end

	if columns.temperature_2m then
		k.retain("weather/now", "place=" .. name, "temp=" .. whole(value("temperature_2m")),
		         "feels=" .. whole(value("apparent_temperature")), "humidity=" .. whole(value("relative_humidity_2m")),
		         "wind=" .. whole(value("wind_speed_10m")), "degrees=" .. degrees, "speed=" .. speed,
		         sky(value("weather_code"), value("is_day") == "0"))
	elseif columns.temperature_2m_max then
		-- the first row is today
		if day > 0 then
			k.retain(("weather/day/%d"):format(day), "date=" .. value("time"),
			         "high=" .. whole(value("temperature_2m_max")), "low=" .. whole(value("temperature_2m_min")),
			         sky(value("weather_code"), false))
		end
		day = day + 1
	end
end
