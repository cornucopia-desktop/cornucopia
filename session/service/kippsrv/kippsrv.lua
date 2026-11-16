-- kippsrv on fig: the shipped default, used when ~/.config/kippsrv/kippsrv.lua is absent.

local lua = "/usr/share/kippsrv/lua"

return {
	socket = "$XDG_RUNTIME_DIR/kippsrv.sock",
	state  = "$XDG_RUNTIME_DIR/kippsrv.state",

	sources = {
		{ name = "tray", watcher = true, adapter = lua .. "/tray/snw.lua" },
		{ name = "notify", notify = true, adapter = lua .. "/notify/fdo.lua" },

		-- oranger speaks kipp, so the adapter only splits lines. WM_LINE goes back on this socket.
		{ name = "wm", adapter = lua .. "/kipp.lua", sock = "$XDG_RUNTIME_DIR/oranger/kipp" },

		-- The stream before the seed: a command goes to the first source that names the adapter.
		{ name = "bt", adapter = lua .. "/bt/bluez.lua", system = true,
		  dbus = {"type='signal',sender='org.bluez',interface='org.freedesktop.DBus.ObjectManager'",
		          "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties'"} },
		{ name = "bt-seed", adapter = lua .. "/bt/bluez.lua",
		  exec = {"busctl", "--system", "--json=short", "call", "org.bluez", "/",
		          "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"} },

		{ name = "net", adapter = lua .. "/net/nm.lua",
		  exec = {"nmcli", "-t", "-f", "UUID,NAME,TYPE,DEVICE", "connection", "show"},
		  every = 5000 },

		-- A person drives these, so they never back off.
		{ name = "audio", adapter = lua .. "/audio/pw.lua", throttle = false,
		  exec = {"pactl", "list", "short", "sinks"}, every = 2000 },
		{ name = "backlight", adapter = lua .. "/backlight/brightnessctl.lua", throttle = false,
		  exec = {"brightnessctl", "-m"}, every = 2000 },

		{ name = "power", adapter = lua .. "/power/upower.lua",
		  exec = {"upower", "-d"}, every = 10000 },
	},
}
