-- oranger's default configuration. Installed to $DATADIR/oranger/oranger.lua and read
-- when $XDG_CONFIG_HOME/oranger/oranger.lua is absent.
--
-- To change any of it, copy this file:
--
--     mkdir -p ~/.config/oranger
--     cp /usr/share/oranger/oranger.lua ~/.config/oranger/
--
-- A Lua config replaces the whole key table, so what is here is everything
-- the keyboard does. That includes the VT switches at the bottom.

local mod  = "SUPER"
local term = "foot"
local menu = "sc2host figer"

-- wlr_direction, which focusmon and tagmon take as a plain number.
local LEFT, RIGHT = 4, 8

oranger.config({
  general    = { border_size = 1, gaps = 0 },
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

oranger.bind(mod .. " + SHIFT + Return", "Terminal",     oranger.dsp.spawn(term))
oranger.bind(mod .. " + P",              "Run",          oranger.dsp.spawn(menu))
oranger.bind(mod .. " + SHIFT + C",      "Close window", oranger.dsp.killclient())
oranger.bind(mod .. " + SHIFT + Q",      "Leave",        oranger.dsp.quit())
oranger.bind("CTRL + ALT + Terminate_Server", "Leave",   oranger.dsp.quit())

oranger.bind(mod .. " + J",         "Focus next",     oranger.dsp.focusstack(1))
oranger.bind(mod .. " + K",         "Focus prev",     oranger.dsp.focusstack(-1))
oranger.bind(mod .. " + Return",    "Zoom",           oranger.dsp.zoom())
oranger.bind(mod .. " + I",         "More masters",   oranger.dsp.incnmaster(1))
oranger.bind(mod .. " + D",         "Fewer masters",  oranger.dsp.incnmaster(-1))
oranger.bind(mod .. " + H",         "Shrink master",  oranger.dsp.setmfact(-0.05))
oranger.bind(mod .. " + L",         "Grow master",    oranger.dsp.setmfact(0.05))

oranger.bind(mod .. " + T",             "Tile",         oranger.dsp.setlayout("tile"))
oranger.bind(mod .. " + F",             "Float all",    oranger.dsp.setlayout("floating"))
oranger.bind(mod .. " + M",             "Monocle",      oranger.dsp.setlayout("monocle"))
oranger.bind(mod .. " + space",         "Last layout",  oranger.dsp.setlayout())
oranger.bind(mod .. " + SHIFT + space", "Float window", oranger.dsp.togglefloating())
oranger.bind(mod .. " + E",             "Fullscreen",   oranger.dsp.togglefullscreen())

oranger.bind(mod .. " + comma",           "Monitor left",  oranger.dsp.focusmon(LEFT))
oranger.bind(mod .. " + period",          "Monitor right", oranger.dsp.focusmon(RIGHT))
oranger.bind(mod .. " + SHIFT + comma",   "Send left",     oranger.dsp.tagmon(LEFT))
oranger.bind(mod .. " + SHIFT + period",  "Send right",    oranger.dsp.tagmon(RIGHT))

-- 0 is every tag, -1 is the set that was up before.
oranger.bind(mod .. " + Tab",       "Last tags", oranger.dsp.view(-1))
oranger.bind(mod .. " + 0",         "All tags",  oranger.dsp.view(0))
oranger.bind(mod .. " + SHIFT + 0", "Pin",       oranger.dsp.tag(0))

for i = 1, 9 do
  oranger.bind(mod .. " + " .. i,                 "Tag " .. i,       oranger.dsp.view(i))
  oranger.bind(mod .. " + CTRL + " .. i,          "Also show " .. i, oranger.dsp.toggleview(i))
  oranger.bind(mod .. " + SHIFT + " .. i,         "Move to " .. i,   oranger.dsp.tag(i))
  oranger.bind(mod .. " + CTRL + SHIFT + " .. i,  "Also on " .. i,   oranger.dsp.toggletag(i))
end

-- The X server used to own these. Without them there is no way off the seat.
for i = 1, 12 do
  oranger.bind("CTRL + ALT + XF86Switch_VT_" .. i, nil, oranger.dsp.chvt(i))
end
