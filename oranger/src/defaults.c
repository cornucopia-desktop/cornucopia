/* See LICENSE file for copyright and license details. */
/* The compiled-in fallback when no Lua config loads. oranger.config()
 * writes these tunables, and a reload re-applies them. */
#include <linux/input-event-codes.h>
#include <wlr/util/log.h>

#include "oranger.h"

#define COLOR(hex)    { ((hex >> 24) & 0xFF) / 255.0f, \
                        ((hex >> 16) & 0xFF) / 255.0f, \
                        ((hex >> 8) & 0xFF) / 255.0f, \
                        (hex & 0xFF) / 255.0f }
#define MODKEY WLR_MODIFIER_LOGO

/* appearance */
int sloppyfocus               = 1;  /* focus follows mouse */
int bypass_surface_visibility = 0;  /* 1 means idle inhibitors will disable idle tracking even if it's surface isn't visible  */
unsigned int borderpixels         = 1;  /* border pixel of windows */
int gappixels                     = 0;  /* between windows, and at the screen edge */
float rootcolor[]             = COLOR(0x222222ff);
float bordercolor[]           = COLOR(0x444444ff);
float focuscolor[]            = COLOR(0x005577ff);
float urgentcolor[]           = COLOR(0xff0000ff);
/* This conforms to the xdg-protocol. Set the alpha to zero to restore the old behavior */
float fullscreen_background[]         = {0.0f, 0.0f, 0.0f, 1.0f}; /* You can also use glsl colors */
int animation_enabled              = 0;    /* off until asked for */
int animation_divisor              = 6;    /* x += (target - x) / n */
int animation_snap                 = 2;    /* pixels, or it inches */
float active_opacity          = 1.0f;
float inactive_opacity        = 1.0f;  /* 1.0 means no fading */

/* logging */
int log_level = WLR_ERROR;

const Rule rules[] = {
	/* app_id             title       tags mask     isfloating   monitor */
	{ "Gimp_EXAMPLE",     NULL,       0,            1,           -1 }, /* Start on currently visible tags floating, not tiled */
	{ "firefox_EXAMPLE",  NULL,       1 << 8,       0,           -1 }, /* Start on ONLY tag "9" */
	/* default/example rule: can be changed but cannot be eliminated; at least one rule must exist */
};
const size_t rulecount = LENGTH(rules);

const Layout layouts[] = {
	/* symbol     name        arrange function */
	{ "[]=",      "tile",     tile },
	{ "><>",      "floating", NULL },  /* no arrange function means floating */
	{ "[M]",      "monocle",  monocle },
};
const size_t layoutcount = LENGTH(layouts);

/* (x=-1, y=-1) is reserved as an "autoconfigure" monitor position indicator
 * WARNING: negative values other than (-1, -1) cause problems with Xwayland clients due to
 * https://gitlab.freedesktop.org/xorg/xserver/-/issues/899 */
const MonitorRule monitorrules[] = {
	/* name        masterfactor, mastercount, scale, layout, transform (rotate/reflect), x, y */
	{ NULL,       0.55f, 1,      1,    &layouts[0], WL_OUTPUT_TRANSFORM_NORMAL,   -1,  -1 },
	/* default monitor rule: can be changed but cannot be eliminated; at least one monitor rule must exist */
};
const size_t monitorrulecount = LENGTH(monitorrules);

/* keyboard */
struct xkb_rule_names xkb_rules = {
	/* can specify fields: rules, model, layout, variant, options */
	.options = NULL,
};
int repeat_rate = 40;
int repeat_delay = 250;

/* trackpad */
int tap_to_click = 1;
int tap_and_drag = 1;
int drag_lock = 1;
int natural_scrolling = 0;
int disable_while_typing = 1;
int left_handed = 0;
int middle_button_emulation = 0;
enum libinput_config_scroll_method scroll_method = LIBINPUT_CONFIG_SCROLL_2FG;
/* two fingers is a right click anywhere on the pad */
enum libinput_config_click_method click_method = LIBINPUT_CONFIG_CLICK_METHOD_CLICKFINGER;
uint32_t send_events_mode = LIBINPUT_CONFIG_SEND_EVENTS_ENABLED;
enum libinput_config_accel_profile acceleration_profile = LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE;
double acceleration_speed = 0.0;
enum libinput_config_tap_button_map button_map = LIBINPUT_CONFIG_TAP_MAP_LRM;

float slotaspect = 4.0f / 3.0f;
float bottomheight = 0.3f;

/* when no Lua config loads: enough to open a terminal, fix it and reload. VT switches are built in. */
const Key keys[] = {
	{ MODKEY,                    XKB_KEY_Return, "foot",    "Terminal" },
	{ MODKEY|WLR_MODIFIER_SHIFT, XKB_KEY_r,      ":reload", "Reload" },
	{ MODKEY|WLR_MODIFIER_SHIFT, XKB_KEY_q,      ":quit",   "Leave" },
	{ WLR_MODIFIER_CTRL|WLR_MODIFIER_ALT, XKB_KEY_Terminate_Server, ":quit", "Leave" },
};
const size_t keycount = LENGTH(keys);

const Button buttons[] = {
	{ MODKEY, BTN_LEFT,   moveresize,     {.unsignedinteger = CurMove} },
	{ MODKEY, BTN_MIDDLE, togglefloating, {0} },
	{ MODKEY, BTN_RIGHT,  moveresize,     {.unsignedinteger = CurResize} },
};
const size_t buttoncount = LENGTH(buttons);
