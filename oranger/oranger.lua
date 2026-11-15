-- oranger's default configuration. Installed to $DATADIR/oranger/oranger.lua and read
-- when $XDG_CONFIG_HOME/oranger/oranger.lua is absent.
--
-- To change any of it, copy this file:
--
--     mkdir -p ~/.config/oranger
--     cp /usr/share/oranger/oranger.lua ~/.config/oranger/
--
-- A Lua config replaces the whole key table; Ctrl+Alt+F1-F12 stay built in.
-- A bind's value is a :builtin step, a command to launch, or a line for plumer.

local mod = "SUPER"

oranger.config({
  general    = { border_size = 1, gaps = 0 },
  -- with the sides out, main keeps this shape and they split the rest; bottom lies over main
  slots      = { aspect = "4:3", bottom = 0.3 },
  colors     = {
    focus  = "#005577",
    border = "#444444",
    urgent = "#ff0000",
    root   = "#222222",
  },
  decoration = { active_opacity = 1.0, inactive_opacity = 1.0 },
  animation  = { enabled = false, divisor = 6, snap = 2 },
  input      = {
    follow_mouse = true,
    repeat_rate  = 40,
    repeat_delay = 250,
    touchpad = {
      tap = true, tap_and_drag = true, drag_lock = true, dwt = true,
      -- Off is the direction a wheel scrolls. On is GNOME's and macOS's.
      natural_scroll = false,
      -- Two fingers anywhere, not one finger in the corner.
      click_method = "clickfinger",
    },
  },
})

require("tabs")

oranger.slot("left",   { app = "sc2st" })
oranger.slot("right",  { app = "sc2fm-side" })
oranger.slot("bottom", { app = "plumer" })

oranger.bind(mod .. " + Return",       "Terminal",      "foot")
oranger.bind(mod .. " + P",            "Run",           "wmenu-run")
oranger.bind(mod .. " + SHIFT + C",    "Close window",  ":close #")
oranger.bind(mod .. " + SHIFT + R",    "Reload",        ":reload")
oranger.bind(mod .. " + SHIFT + Q",    "Leave",         ":quit")
oranger.bind("CTRL + ALT + Terminate_Server", "Leave",  ":quit")

oranger.bind(mod .. " + J",            "Focus next",    ":focus #+1")
oranger.bind(mod .. " + K",            "Focus prev",    ":focus #-1")
oranger.bind(mod .. " + SHIFT + J",    "Move down",     ":move # #+1")
oranger.bind(mod .. " + SHIFT + K",    "Move up",       ":move # #-1")
oranger.bind(mod .. " + SHIFT + Return", "To main",     ":move # #1")
oranger.bind(mod .. " + I",            "More masters",  ":nmaster +1")
oranger.bind(mod .. " + D",            "Fewer masters", ":nmaster -1")
oranger.bind(mod .. " + H",            "Shrink master", ":mfact -0.05")
oranger.bind(mod .. " + L",            "Grow master",   ":mfact +0.05")

oranger.bind(mod .. " + T",            "Tile",          ":layout tile")
oranger.bind(mod .. " + F",            "Float all",     ":layout floating")
oranger.bind(mod .. " + M",            "Monocle",       ":layout monocle")
oranger.bind(mod .. " + G",            "Tabs",          ":layout tabs")
oranger.bind(mod .. " + space",        "Last layout",   ":layout")
oranger.bind(mod .. " + SHIFT + space", "Float window", ":float #")
oranger.bind(mod .. " + E",            "Fullscreen",    ":full #")
oranger.bind(mod .. " + S",            "Side slots",    ":toggle left")
oranger.bind(mod .. " + grave",        "Drawer",        ":show bottom")
oranger.bind(mod .. " + SHIFT + grave", "Hide drawer",  ":toggle bottom")

oranger.bind(mod .. " + comma",          "Monitor left",  ":monitor -1")
oranger.bind(mod .. " + period",         "Monitor right", ":monitor +1")
oranger.bind(mod .. " + SHIFT + comma",  "Send left",     ":monitor -1 #")
oranger.bind(mod .. " + SHIFT + period", "Send right",    ":monitor +1 #")

for workspace = 1, 9 do
  oranger.bind(mod .. " + " .. workspace,         "Workspace " .. workspace, ":focus @" .. workspace)
  oranger.bind(mod .. " + SHIFT + " .. workspace, "Move to " .. workspace,   ":move # @" .. workspace)
end
