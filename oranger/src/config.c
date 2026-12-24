/* See LICENSE file for copyright and license details. */
#define _XOPEN_SOURCE 700 /* realpath */
#include <ctype.h>
#include <float.h>
#include <fnmatch.h>
#include <limits.h>
#include <stdarg.h>
#include <sys/inotify.h>
#include <sys/stat.h>
#include <linux/input-event-codes.h>
#include "oranger.h"
#include "base16.h"
#include "forms.h"
#include "raster.h"

/* a file built into the binary, \0 ended; the path is from the Makefile's folder */
/* written out when the user has none, and the value of every key the user leaves out: src/oranger.conf
 * with cornucopia's froms resolved by tools/bake, as the DE tarball ships the froms */
EMBED(defaultconfig, "build/oranger.conf");
/* for when the configured scheme cannot be read */
EMBED(defaultscheme, "../vendor/base16/gruvbox-dark.yaml");

enum { ArgumentNone, ArgumentProgram, ArgumentAction, ArgumentTag, ArgumentPlace, ArgumentPercent, ArgumentSide, ArgumentTray, ArgumentSwitch, ArgumentConsole, ArgumentDrag };

typedef struct {
	const char *name;
	void (*function)(const Arg *);
	void (*stepfunction)(const Arg *); /* for a signed argument, +1 or -1 */
	int argument;
} Action;

static const Action actions[] = {
	{ "run",          spawn,            NULL,      ArgumentProgram },
	{ "action",       spawn,            NULL,      ArgumentAction },
	{ "close",        killclient,       NULL,      ArgumentNone },
	{ "fullscreen",   togglefullscreen, NULL,      ArgumentNone },
	{ "tag",          view,             NULL,      ArgumentTag },
	{ "send",         tag,              NULL,      ArgumentTag },
	{ "all-tags",     viewall,          NULL,      ArgumentNone },
	{ "previous-tag", viewprevious,     NULL,      ArgumentNone },
	{ "tab",          showtab,          focustab,  ArgumentPlace },
	{ "move",         movetab,          shifttab,  ArgumentPlace },
	{ "monitor",      focusmon,         NULL,      ArgumentSide },
	{ "send-monitor", tagmon,           NULL,      ArgumentSide },
	{ "tray",         toggletray,       NULL,      ArgumentTray },
	{ "brightness",   brightnessset,    brightnessstep, ArgumentPercent },
	{ "nightlight",   setnightlight,    NULL,      ArgumentSwitch },
	{ "stayawake",    setstayawake,     NULL,      ArgumentSwitch },
	{ "lock",         lockscreen,       NULL,      ArgumentNone },
	{ "vt",           chvt,             NULL,      ArgumentConsole },
	{ "reload",       reload,           NULL,      ArgumentNone },
	{ "quit",         quit,             NULL,      ArgumentNone },
	{ "drag",         moveresize,       NULL,      ArgumentDrag },
};

/* each kind, then its keys */
static const char *const knownkeys[][14] = {
	{ "look", "theme", "border", "font", "cells", "icons" },
	{ "focus", "follows-mouse", "idle-when-hidden" },
	{ "keyboard", "mod", "layout", "variant", "options", "model", "repeat-rate", "repeat-delay" },
	{ "pointer", "tap-to-click", "tap-map", "tap-and-drag", "drag-lock", "natural-scrolling",
		"disable-while-typing", "left-handed", "middle-emulation", "scroll", "click",
		"acceleration", "speed", "events" },
	{ "monitor", "match", "x", "y", "scale", "mode", "transform", "tags", "mm", "wallpaper" },
	{ "left", "holds" },
	{ "right", "holds" },
	{ "windows", "aspect", "least-side" },
	{ "tray", "toggle", "friction", "click", "opacity" },
	{ "opacity", "value", "apps" },
	{ "border", "apps" },
	{ "nightlight", "temperature" },
	{ "wallpaper", "name", "image", "folder", "list", "color", "sec-delay", "fit", "order" },
	{ "assign", "app", "title", "tag" },
	{ "bind", "keys", "button" },
	{ "action", "name", "glyph", "run", "running" },
};

static const Choice yesno[] = { { "no", 0 }, { "yes", 1 }, { NULL, 0 } };
static const Choice modifiernames[] = {
	{ "super", WLR_MODIFIER_LOGO }, { "alt", WLR_MODIFIER_ALT },
	{ "ctrl", WLR_MODIFIER_CTRL }, { "shift", WLR_MODIFIER_SHIFT }, { NULL, 0 } };
static const Choice buttonnames[] = {
	{ "left", BTN_LEFT }, { "right", BTN_RIGHT }, { "middle", BTN_MIDDLE }, { NULL, 0 } };
static const Choice sides[] = {
	{ "left", WLR_DIRECTION_LEFT }, { "right", WLR_DIRECTION_RIGHT }, { NULL, 0 } };
const Choice traysides[] = { { "left", TrayLeft }, { "right", TrayRight }, { NULL, 0 } };
static const Choice drags[] = { { "move", CurMove }, { "resize", CurResize }, { NULL, 0 } };
const Choice switches[] = {
	{ "on", SwitchOn }, { "off", SwitchOff }, { "toggle", SwitchToggle }, { NULL, 0 } };
static const Choice *const argumentchoices[] = {
	[ArgumentSide] = sides, [ArgumentTray] = traysides, [ArgumentSwitch] = switches, [ArgumentDrag] = drags };
static const Choice holdings[] = { { "tray", HoldsTray }, { "nothing", HoldsNothing }, { NULL, 0 } };
static const Choice toggles[] = { { "focused", ToggleFocused }, { "all", ToggleAll }, { NULL, 0 } };
static const Choice trayclicks[] = {
	{ "open", ClickOpen }, { "request", ClickRequest }, { "both", ClickOpen | ClickRequest }, { NULL, 0 } };
static const Choice tapmaps[] = {
	{ "left-right-middle", LIBINPUT_CONFIG_TAP_MAP_LRM },
	{ "left-middle-right", LIBINPUT_CONFIG_TAP_MAP_LMR }, { NULL, 0 } };
static const Choice scrolls[] = {
	{ "two-finger", LIBINPUT_CONFIG_SCROLL_2FG }, { "edge", LIBINPUT_CONFIG_SCROLL_EDGE },
	{ "button", LIBINPUT_CONFIG_SCROLL_ON_BUTTON_DOWN },
	{ "none", LIBINPUT_CONFIG_SCROLL_NO_SCROLL }, { NULL, 0 } };
static const Choice clicks[] = {
	{ "areas", LIBINPUT_CONFIG_CLICK_METHOD_BUTTON_AREAS },
	{ "fingers", LIBINPUT_CONFIG_CLICK_METHOD_CLICKFINGER },
	{ "none", LIBINPUT_CONFIG_CLICK_METHOD_NONE }, { NULL, 0 } };
static const Choice accelerations[] = {
	{ "adaptive", LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE },
	{ "flat", LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT }, { NULL, 0 } };
static const Choice transforms[] = {
	{ "normal", WL_OUTPUT_TRANSFORM_NORMAL }, { "90", WL_OUTPUT_TRANSFORM_90 },
	{ "180", WL_OUTPUT_TRANSFORM_180 }, { "270", WL_OUTPUT_TRANSFORM_270 },
	{ "flipped", WL_OUTPUT_TRANSFORM_FLIPPED }, { "flipped-90", WL_OUTPUT_TRANSFORM_FLIPPED_90 },
	{ "flipped-180", WL_OUTPUT_TRANSFORM_FLIPPED_180 }, { "flipped-270", WL_OUTPUT_TRANSFORM_FLIPPED_270 },
	{ NULL, 0 } };
static const Choice fits[] = {
	{ "fill", FitFill }, { "fit", FitFit }, { "center", FitCenter }, { "tile", FitTile },
	{ "stretch", FitStretch }, { NULL, 0 } };
static const Choice orders[] = { { "name", OrderName }, { "shuffle", OrderShuffle }, { NULL, 0 } };
static const char *const sourcekeys[] = { [SourceImage] = "image", [SourceFolder] = "folder", [SourceList] = "list",
	[SourceColor] = "color" };
/* a monitor's :wallpaper can name these with no form of their own */
static const WallpaperForm builtinwallpapers[] = {
	{ .name = "orange-slices", .source = SourceBuiltin, .builtin = BuiltinOrangeSlices, .fit = FitFill } };
static const Choice eventmodes[] = {
	{ "on", LIBINPUT_CONFIG_SEND_EVENTS_ENABLED }, { "off", LIBINPUT_CONFIG_SEND_EVENTS_DISABLED },
	{ "off-with-mouse", LIBINPUT_CONFIG_SEND_EVENTS_DISABLED_ON_EXTERNAL_MOUSE }, { NULL, 0 } };

int followsmouse;
int idlewhenhidden;
unsigned int borderpixels;
uint32_t scheme[16];
FontSource fontsource;
uint32_t cellheight;
SideForm sideforms[2];
double windowaspect;
int leastsidecells;
int traytoggle;
double trayfriction;
int trayclick;
float trayopacity;
int nightlighttemperature;
float rootcolor[4];
float bordercolor[4];
float focuscolor[4];
float urgentcolor[4];
struct xkb_rule_names xkb_rules;
int repeat_rate;
int repeat_delay;
int tap_to_click;
int tap_and_drag;
int drag_lock;
int natural_scrolling;
int disable_while_typing;
int left_handed;
int middle_button_emulation;
enum libinput_config_scroll_method scroll_method;
enum libinput_config_click_method click_method;
uint32_t send_events_mode;
enum libinput_config_accel_profile acceleration_profile;
double acceleration_speed;
enum libinput_config_tap_button_map button_map;
Key *keys;
size_t keycount;
Button *buttons;
size_t buttoncount;
Rule *rules;
size_t rulecount;

/* the lines between these two in the user's config list the monitors plugged in */
static const char listbegin[] = "; --! detected monitors";
static const char listend[] = "; --! end !--";

/* an (opacity ...) form: its :apps globs and value */
typedef struct {
	const forms_value *apps;
	float value;
} AppOpacity;

static MonitorForm *monitorforms;
static size_t monitorformcount;
static AppOpacity *opacities;
static size_t opacitycount;
static const forms_value **borderapps; /* the :apps of each (border ...) form */
static size_t borderappcount;
static WallpaperForm *wallpaperforms;
static size_t wallpaperformcount;
static forms_file *defaults;   /* the built-in oranger.conf */
static forms_file *userconfig; /* its text backs xkb_rules, rules and run's programs */
static char configpath[PATH_MAX];
static char *configwritten;    /* what listmonitors last wrote, so that write is no reload */
static uint32_t modkey;

/* a file the config read, in the folder its watch is on; a symbolic link's target */
typedef struct {
	int watch;
	int isconfig; /* listmonitors writes it */
	char path[PATH_MAX];
} WatchedFile;

static int configwatch = -1;
static struct wl_event_source *configwatchsource;
static WatchedFile *watchedfiles;
static size_t watchedcount;

static void
problem(const forms_value *form, const char *format, ...)
{
	va_list arguments;
	fprintf(stderr, "oranger: %s: ", configpath);
	if (form)
		fprintf(stderr, "(%s ...): ", forms_kind(form));
	va_start(arguments, format);
	vfprintf(stderr, format, arguments);
	va_end(arguments);
	fputc('\n', stderr);
}

/* :key in the first form of this kind that has it */
static const forms_value *
field(forms_file *file, const char *kind, const char *key)
{
	const forms_value *all = forms_all(file), *value;
	uint32_t index;
	for (index = 0; index < all->length; index++) {
		if (!strcmp(forms_kind(&all->items[index]), kind)
				&& (value = forms_field(file, &all->items[index], key)))
			return value;
	}
	return NULL;
}

const Choice *
findchoice(const Choice *choices, const char *name)
{
	for (; choices->name; choices++) {
		if (!strcmp(choices->name, name))
			return choices;
	}
	return NULL;
}

/* the user's value when it is one of choices, else the built-in one */
static int
choose(const char *kind, const char *key, const Choice *choices)
{
	const forms_value *value = field(userconfig, kind, key);
	const Choice *choice;
	if (value && value->type != FORMS_LIST && (choice = findchoice(choices, value->text)))
		return choice->value;
	if (value)
		problem(NULL, "(%s :%s ...) is not one of its choices", kind, key);
	return findchoice(choices, field(defaults, kind, key)->text)->value;
}

/* forms_integer, as an int */
static int
readinteger(const forms_value *value, int low, int high, int *number)
{
	int64_t whole;
	if (!forms_integer(value, low, high, &whole))
		return 0;
	*number = (int)whole;
	return 1;
}

/* the user's value when it is a number, else the built-in one */
static double
number(const char *kind, const char *key)
{
	const forms_value *value = field(userconfig, kind, key);
	double result = 0;
	if (forms_decimal(value, &result))
		return result;
	if (value)
		problem(NULL, "(%s :%s ...) is not a number", kind, key);
	forms_decimal(field(defaults, kind, key), &result);
	return result;
}

/* the user's value moved into low to high when it is a whole number, else the built-in one */
static int
integer(const char *kind, const char *key, int low, int high)
{
	const forms_value *value = field(userconfig, kind, key);
	int64_t result = low;
	if (forms_integer_clamped(value, low, high, &result))
		return (int)result;
	if (value)
		problem(NULL, "(%s :%s ...) is not a whole number", kind, key);
	forms_integer_clamped(field(defaults, kind, key), low, high, &result);
	return (int)result;
}

/* (left :holds ...): tray or nothing bare, or an app's namespace glob in quotes */
static int
readholds(const forms_value *value, SideForm *form)
{
	const Choice *choice;
	if (value->type == FORMS_TEXT && value->length && value->length < sizeof(form->app)) {
		form->holds = HoldsApp;
		memcpy(form->app, value->text, value->length + 1);
		return 1;
	}
	if (value->type != FORMS_SYMBOL || !(choice = findchoice(holdings, value->text)))
		return 0;
	form->holds = choice->value;
	return 1;
}

/* the user's :holds of the side, else the built-in one */
static void
readside(int side)
{
	const char *kind = traysides[side].name;
	const forms_value *value = field(userconfig, kind, "holds");
	if (value && readholds(value, &sideforms[side]))
		return;
	if (value)
		problem(NULL, "(%s :holds ...) needs tray, nothing, or an app id in quotes", kind);
	readholds(field(defaults, kind, "holds"), &sideforms[side]);
}

/* "W:H", two whole numbers above 0, as W over H */
static int
readratio(const forms_value *value, double *ratio)
{
	const char *text = value->text;
	char *end;
	unsigned long width, height;

	if (value->type == FORMS_LIST || !isdigit((unsigned char)text[0]))
		return 0;
	width = strtoul(text, &end, 10);
	if (*end != ':' || !isdigit((unsigned char)end[1]))
		return 0;
	height = strtoul(end + 1, &end, 10);
	if (*end || !width || !height)
		return 0;
	*ratio = (double)width / (double)height;
	return 1;
}

/* (windows :aspect W:H): the user's when a ratio, else the built-in one */
static double
aspect(void)
{
	const forms_value *value = field(userconfig, "windows", "aspect");
	double ratio;
	if (value && readratio(value, &ratio))
		return ratio;
	if (value)
		problem(NULL, "(windows :aspect ...) needs a width and a height above 0, like 4:3");
	readratio(field(defaults, "windows", "aspect"), &ratio);
	return ratio;
}

/* the user's text, else the built-in one; NULL when neither has the key */
static const char *
text(const char *kind, const char *key)
{
	const forms_value *value = field(userconfig, kind, key);
	if (!value || value->type == FORMS_LIST)
		value = field(defaults, kind, key);
	return value && value->type != FORMS_LIST ? value->text : NULL;
}

void
setcolor(float color[static 4], uint32_t rgba)
{
	color[0] = (float)((rgba >> 24) & 0xff) / 255.0f;
	color[1] = (float)((rgba >> 16) & 0xff) / 255.0f;
	color[2] = (float)((rgba >> 8) & 0xff) / 255.0f;
	color[3] = (float)(rgba & 0xff) / 255.0f;
}

static void
checkkeys(const forms_value *form)
{
	const char *kind = forms_kind(form);
	size_t row, column;
	uint32_t index;
	const forms_value *item;

	for (row = 0; row < LENGTH(knownkeys) && strcmp(knownkeys[row][0], kind); row++)
		;
	if (row == LENGTH(knownkeys)) {
		problem(form, "no such kind");
		return;
	}
	for (index = 1; index < form->length; index++) {
		item = &form->items[index];
		if (item->type != FORMS_SYMBOL || item->text[0] != ':')
			continue;
		for (column = 1; column < LENGTH(knownkeys[row]) && knownkeys[row][column]
				&& strcmp(knownkeys[row][column], item->text + 1); column++)
			;
		if (column == LENGTH(knownkeys[row]) || !knownkeys[row][column])
			problem(form, "no such key %s", item->text);
		index++; /* past its value */
	}
}

/* "mod+shift+1": the modifiers, and the name in the last part */
static int
readchord(const forms_value *form, const char *chord, uint32_t *modifiers, const char **name)
{
	const Choice *modifier;
	const char *part = chord, *plus;
	char word[32];

	*modifiers = 0;
	while ((plus = strchr(part, '+')) && plus[1]) {
		snprintf(word, sizeof(word), "%.*s", (int)(plus - part), part);
		if (!strcmp(word, "mod")) {
			*modifiers |= modkey;
		} else if ((modifier = findchoice(modifiernames, word))) {
			*modifiers |= (uint32_t)modifier->value;
		} else {
			problem(form, "no such modifier %s in \"%s\"", word, chord);
			return 0;
		}
		part = plus + 1;
	}
	*name = part;
	return 1;
}

/* The first (action :name NAME) form; NULL when there is none. */
static const forms_value *
actionfind(const char *name)
{
	const forms_value *all = forms_all(userconfig);
	uint32_t index;
	for (index = 0; index < all->length; index++) {
		if (!strcmp(forms_kind(&all->items[index]), "action")
				&& !strcmp(forms_field_text(userconfig, &all->items[index], "name"), name))
			return &all->items[index];
	}
	return NULL;
}

/* (:run "PROGRAM" "ARGUMENT" ...): the program and its arguments, NULL ended */
static int
readprogram(const forms_value *form, const forms_value *list, Arg *argument)
{
	const char **program;
	uint32_t index;

	for (index = 1; index < list->length && list->items[index].type != FORMS_LIST; index++)
		;
	if (list->length < 2 || index < list->length) {
		problem(form, "%s takes a program, then its arguments, as text", list->items[0].text);
		return 0;
	}
	program = ecalloc(list->length, sizeof(*program));
	for (index = 1; index < list->length; index++)
		program[index - 1] = list->items[index].text;
	argument->pointer = program;
	return 1;
}

/* (:action NAME): the :run of the (action :name NAME) form, as a shell line */
static int
readnamedaction(const forms_value *form, const forms_value *list, Arg *argument)
{
	const forms_value *name = &list->items[1], *found;
	const char *run, **program;

	if (list->length != 2 || name->type == FORMS_LIST) {
		problem(form, "%s takes an action's name", list->items[0].text);
		return 0;
	}
	if (!(found = actionfind(name->text))) {
		problem(form, "no action named %s", name->text);
		return 0;
	}
	if (!*(run = forms_field_text(userconfig, found, "run"))) {
		problem(found, "%s has no :run", name->text);
		return 0;
	}
	program = ecalloc(4, sizeof(*program));
	program[0] = "sh";
	program[1] = "-c";
	program[2] = run;
	argument->pointer = program;
	return 1;
}

/* (:NAME WORD): a tag, a console, a place or percent (a signed one steps), or a choice */
static int
readword(const forms_value *form, const forms_value *list, const Action *action, void (**function)(const Arg *), Arg *argument)
{
	const forms_value *word = &list->items[1];
	const Choice *choice;
	int number, limit;

	if (list->length != 2 || word->type == FORMS_LIST) {
		problem(form, "%s takes one argument", list->items[0].text);
		return 0;
	}
	switch (action->argument) {
	case ArgumentTag:
		if (!readinteger(word, 1, TAGCOUNT, &number))
			break;
		argument->unsignedinteger = 1u << (number - 1);
		return 1;
	case ArgumentConsole:
		if (!readinteger(word, 1, 12, &number))
			break;
		argument->unsignedinteger = (uint32_t)number;
		return 1;
	case ArgumentPlace:
	case ArgumentPercent:
		limit = action->argument == ArgumentPercent ? 100 : INT_MAX;
		if (!readinteger(word, -limit, limit, &number) || !number)
			break;
		if (word->text[0] == '+' || word->text[0] == '-')
			*function = action->stepfunction;
		argument->integer = number;
		return 1;
	case ArgumentSide:
	case ArgumentTray:
	case ArgumentSwitch:
	case ArgumentDrag:
		if (!(choice = findchoice(argumentchoices[action->argument], word->text)))
			break;
		argument->unsignedinteger = (uint32_t)choice->value;
		return 1;
	}
	problem(form, "%s cannot take %s", list->items[0].text, word->text);
	return 0;
}

/* An action list, (:tab +1): the action, the function its argument picks, and the argument. */
static const Action *
readaction(const forms_value *form, const forms_value *list, void (**function)(const Arg *), Arg *argument)
{
	const forms_value *head = list->items;
	const Action *action;
	int read;

	if (!list->length || head->type != FORMS_SYMBOL || head->text[0] != ':') {
		problem(form, "the action list does not start with an action, like (:close)");
		return NULL;
	}
	for (action = actions; action < END(actions) && strcmp(action->name, head->text + 1); action++)
		;
	if (action == END(actions)) {
		problem(form, "no such action %s", head->text);
		return NULL;
	}
	*function = action->function;
	*argument = (Arg){0};
	switch (action->argument) {
	case ArgumentNone:
		if (!(read = list->length == 1))
			problem(form, "%s takes nothing more", head->text);
		break;
	case ArgumentProgram:
		read = readprogram(form, list, argument);
		break;
	case ArgumentAction:
		read = readnamedaction(form, list, argument);
		break;
	default:
		read = readword(form, list, action, function, argument);
	}
	return read ? action : NULL;
}

/* (bind :keys "CHORD" (ACTION ...)) or (bind :button "CHORD" (ACTION ...)) */
static void
readbind(const forms_value *form)
{
	const forms_value *list = NULL;
	const char *keychord, *buttonchord, *name;
	void (*function)(const Arg *);
	const Choice *button;
	const Action *action;
	uint32_t modifiers, index;
	xkb_keysym_t symbol;
	Arg argument;

	/* the action is the one list that is no key's value */
	for (index = 1; index < form->length; index++) {
		if (form->items[index].type != FORMS_LIST
				|| (form->items[index - 1].type == FORMS_SYMBOL && form->items[index - 1].text[0] == ':'))
			continue;
		if (list) {
			problem(form, "two actions");
			return;
		}
		list = &form->items[index];
	}
	if (!list) {
		problem(form, "no action, like (:close)");
		return;
	}
	keychord = forms_field_text(userconfig, form, "keys");
	buttonchord = forms_field_text(userconfig, form, "button");
	if (!*keychord == !*buttonchord) {
		problem(form, "needs one of :keys and :button");
		return;
	}
	if (!(action = readaction(form, list, &function, &argument)))
		return;

	if (*keychord && action->argument == ArgumentDrag) {
		problem(form, ":drag takes a :button bind");
	} else if (*keychord && readchord(form, keychord, &modifiers, &name)) {
		if ((symbol = xkb_keysym_from_name(name, XKB_KEYSYM_CASE_INSENSITIVE)) != XKB_KEY_NoSymbol) {
			keys = erealloc(keys, (keycount + 1) * sizeof(*keys));
			keys[keycount++] = (Key){ modifiers, symbol, function, argument };
			return;
		}
		problem(form, "no such key %s in \"%s\"", name, keychord);
	} else if (*buttonchord && readchord(form, buttonchord, &modifiers, &name)) {
		if ((button = findchoice(buttonnames, name))) {
			buttons = erealloc(buttons, (buttoncount + 1) * sizeof(*buttons));
			buttons[buttoncount++] = (Button){ modifiers, (unsigned int)button->value, function, argument };
			return;
		}
		problem(form, "no such button %s in \"%s\"", name, buttonchord);
	}
	if (function == spawn)
		free((void *)argument.pointer);
}

/* (assign :app "TEXT" :title "TEXT" :tag N) */
static void
readassign(const forms_value *form)
{
	const char *app = forms_field_text(userconfig, form, "app");
	const char *title = forms_field_text(userconfig, form, "title");
	int tagnumber;

	if (!*app && !*title) {
		problem(form, "needs :app or :title");
	} else if (!readinteger(forms_field(userconfig, form, "tag"), 1, TAGCOUNT, &tagnumber)) {
		problem(form, ":tag needs a number from 1 to %d", TAGCOUNT);
	} else {
		rules = erealloc(rules, (rulecount + 1) * sizeof(*rules));
		rules[rulecount++] = (Rule){ *app ? app : NULL, *title ? title : NULL, 1u << (tagnumber - 1) };
	}
}

/* a form's :apps list of app id globs; NULL, said, when there is none. A list in it is said, and matches nothing. */
static const forms_value *
readapps(const forms_value *form)
{
	const forms_value *apps = forms_field(userconfig, form, "apps");
	uint32_t index;

	if (!apps || apps->type != FORMS_LIST || !apps->length) {
		problem(form, ":apps needs a list of app ids, like (\"foot\" \"kitty\")");
		return NULL;
	}
	for (index = 0; index < apps->length; index++) {
		if (apps->items[index].type == FORMS_LIST)
			problem(form, ":apps holds a list, not an app id");
	}
	return apps;
}

static int
appsmatch(const forms_value *apps, const char *appid)
{
	uint32_t index;
	for (index = 0; index < apps->length; index++) {
		if (apps->items[index].type != FORMS_LIST && !fnmatch(apps->items[index].text, appid, 0))
			return 1;
	}
	return 0;
}

/* (opacity :value N :apps ("GLOB" ...)) */
static void
readopacity(const forms_value *form)
{
	const forms_value *apps;
	double opacity;

	if (!forms_decimal(forms_field(userconfig, form, "value"), &opacity) || opacity < 0 || opacity > 1) {
		problem(form, ":value needs a number from 0 to 1");
		return;
	}
	if (!(apps = readapps(form)))
		return;
	opacities = erealloc(opacities, (opacitycount + 1) * sizeof(*opacities));
	opacities[opacitycount++] = (AppOpacity){ apps, (float)opacity };
}

/* (border :apps ("GLOB" ...)) */
static void
readborder(const forms_value *form)
{
	const forms_value *apps;

	if (!(apps = readapps(form)))
		return;
	borderapps = erealloc(borderapps, (borderappcount + 1) * sizeof(*borderapps));
	borderapps[borderappcount++] = apps;
}

/* a choice key of a form; its first choice when left out */
static int
formchoice(const forms_value *form, const char *key, const Choice *choices)
{
	const forms_value *value = forms_field(userconfig, form, key);
	const Choice *choice;
	if (value && value->type != FORMS_LIST && (choice = findchoice(choices, value->text)))
		return choice->value;
	if (value)
		problem(form, ":%s is not one of its choices", key);
	return choices[0].value;
}

/* "#RRGGBB" as opaque RGBA */
static int
readcolor(const char *text, uint32_t *rgba)
{
	if (text[0] != '#' || strlen(text) != 7 || strspn(text + 1, "0123456789abcdefABCDEF") != 6)
		return 0;
	*rgba = (uint32_t)strtoul(text + 1, NULL, 16) << 8 | 0xff;
	return 1;
}

/* (wallpaper :name NAME :image|:folder|:list "PATH"|:color "#RRGGBB" :sec-delay N :fit NAME :order NAME) */
static void
readwallpaper(const forms_value *form)
{
	WallpaperForm wallpaper = {0};
	const char *name = forms_field_text(userconfig, form, "name");
	const forms_value *value, *delay = forms_field(userconfig, form, "sec-delay");
	int source, sources = 0;

	if (!*name || strlen(name) >= sizeof(wallpaper.name)) {
		problem(form, "needs a :name, shorter than %zu characters", sizeof(wallpaper.name));
		return;
	}
	for (source = SourceImage; source <= SourceColor; source++) {
		if (forms_field(userconfig, form, sourcekeys[source])) {
			sources++;
			wallpaper.source = source;
		}
	}
	if (sources != 1) {
		problem(form, "needs one of :image, :folder, :list and :color");
		return;
	}
	value = forms_field(userconfig, form, sourcekeys[wallpaper.source]);
	if (wallpaper.source == SourceColor) {
		if (value->type == FORMS_LIST || !readcolor(value->text, &wallpaper.color)) {
			problem(form, ":color needs \"#RRGGBB\"");
			return;
		}
	} else if (value->type == FORMS_LIST || !forms_path(value->text, wallpaper.path, sizeof(wallpaper.path))) {
		problem(form, ":%s needs a full path, or one starting with ~/", sourcekeys[wallpaper.source]);
		return;
	}
	if (!slideshow(&wallpaper) && delay) {
		problem(form, ":%s takes no :sec-delay", sourcekeys[wallpaper.source]);
	} else if (slideshow(&wallpaper) && !readinteger(delay, 1, INT_MAX, &wallpaper.seconds)) {
		problem(form, ":%s needs :sec-delay, in whole seconds above 0", sourcekeys[wallpaper.source]);
		return;
	}
	snprintf(wallpaper.name, sizeof(wallpaper.name), "%s", name);
	wallpaper.fit = formchoice(form, "fit", fits);
	wallpaper.order = formchoice(form, "order", orders);
	wallpaperforms = erealloc(wallpaperforms, (wallpaperformcount + 1) * sizeof(*wallpaperforms));
	wallpaperforms[wallpaperformcount++] = wallpaper;
}

/* the first (wallpaper :name NAME) form, else the one built in by that name; NULL when there is none */
static const WallpaperForm *
wallpaperfind(const char *name)
{
	const WallpaperForm *wallpaper;
	for (wallpaper = wallpaperforms; wallpaper < wallpaperforms + wallpaperformcount; wallpaper++) {
		if (!strcmp(wallpaper->name, name))
			return wallpaper;
	}
	for (wallpaper = builtinwallpapers; wallpaper < builtinwallpapers + LENGTH(builtinwallpapers); wallpaper++) {
		if (!strcmp(wallpaper->name, name))
			return wallpaper;
	}
	return NULL;
}

/* (monitor :match "GLOB" :x N :y N :scale N :mode "WxH@HZ" :transform NAME :tags (N ...) :wallpaper NAME) */
static void
readmonitor(const forms_value *form)
{
	MonitorForm monitor = { .match = forms_field_text(userconfig, form, "match") };
	const forms_value *x = forms_field(userconfig, form, "x"), *y = forms_field(userconfig, form, "y");
	const forms_value *scale = forms_field(userconfig, form, "scale"), *mode = forms_field(userconfig, form, "mode");
	const forms_value *transform = forms_field(userconfig, form, "transform"), *tags = forms_field(userconfig, form, "tags");
	const forms_value *mm = forms_field(userconfig, form, "mm"), *wallpaper = forms_field(userconfig, form, "wallpaper");
	const Choice *choice;
	double refresh, decimal;
	char *end;
	int number, consumed = 0;
	uint32_t index;

	if (!*monitor.match) {
		problem(form, "needs :match");
		return;
	}
	monitor.haswildcard = strpbrk(monitor.match, "*?[") != NULL;
	if (x || y) {
		monitor.hasposition = readinteger(x, INT_MIN, INT_MAX, &monitor.x) && readinteger(y, INT_MIN, INT_MAX, &monitor.y);
		if (!monitor.hasposition)
			problem(form, ":x and :y go together, as numbers");
	}
	if (scale) {
		if ((monitor.hasscale = forms_decimal(scale, &decimal) && decimal > 0 && decimal <= FLT_MAX))
			monitor.scale = (float)decimal;
		else
			problem(form, ":scale needs a number above 0");
	}
	if (mode) {
		monitor.hasmode = mode->type != FORMS_LIST
				&& sscanf(mode->text, "%dx%d%n", &monitor.width, &monitor.height, &consumed) == 2
				&& monitor.width > 0 && monitor.height > 0;
		if (monitor.hasmode && mode->text[consumed] == '@') {
			refresh = strtod(mode->text + consumed + 1, &end);
			monitor.hasrefresh = !*end && refresh > 0 && refresh <= INT_MAX / 1000;
			if ((monitor.hasmode = monitor.hasrefresh))
				monitor.refresh = (int)(refresh * 1000);
		} else if (monitor.hasmode && mode->text[consumed]) {
			monitor.hasmode = 0;
		}
		if (!monitor.hasmode)
			problem(form, ":mode needs \"WIDTHxHEIGHT\" or \"WIDTHxHEIGHT@HZ\"");
	}
	if (transform) {
		if (transform->type != FORMS_LIST && (choice = findchoice(transforms, transform->text))) {
			monitor.hastransform = 1;
			monitor.transform = (enum wl_output_transform)choice->value;
		} else {
			problem(form, ":transform is not one of its choices");
		}
	}
	if (tags) {
		monitor.hastags = tags->type == FORMS_LIST;
		for (index = 0; monitor.hastags && index < tags->length; index++) {
			if ((monitor.hastags = readinteger(&tags->items[index], 1, TAGCOUNT, &number)))
				monitor.tags |= 1u << (number - 1);
		}
		if (!monitor.hastags) {
			monitor.tags = 0;
			problem(form, ":tags needs a list of tags, like (1 2 3)");
		}
	}
	if (mm) {
		if (!(monitor.hasmm = readinteger(mm, 1, INT_MAX, &monitor.mm)))
			problem(form, ":mm needs the panel's width in millimetres, above 0");
	}
	if (wallpaper) {
		monitor.wallpaper = wallpaper->text;
		if (!(monitor.haswallpaper = wallpaper->type != FORMS_LIST))
			problem(form, ":wallpaper needs a (wallpaper :name ...)");
	}
	monitorforms = erealloc(monitorforms, (monitorformcount + 1) * sizeof(*monitorforms));
	monitorforms[monitorformcount++] = monitor;
}

static void
identify(struct wlr_output *output, char *identifier, size_t size)
{
	snprintf(identifier, size, "%s %s %s", output->make ? output->make : "Unknown",
			output->model ? output->model : "Unknown", output->serial ? output->serial : "Unknown");
}

/* Every form matching the output, by connector or by "make model serial", merged:
 * wildcard forms first, so a form without one overrides them, and a later form an earlier one.
 * Returns how many matched. */
int
monitorform(struct wlr_output *output, MonitorForm *form)
{
	char identifier[256];
	const MonitorForm *other;
	int pass, matched = 0;

	identify(output, identifier, sizeof(identifier));
	*form = (MonitorForm){0};
	for (pass = 1; pass >= 0; pass--) {
		for (other = monitorforms; other < monitorforms + monitorformcount; other++) {
			if (other->haswildcard != pass || (fnmatch(other->match, output->name, 0)
					&& fnmatch(other->match, identifier, 0)))
				continue;
			matched++;
			if (other->hasposition) {
				form->hasposition = 1;
				form->x = other->x;
				form->y = other->y;
			}
			if (other->hasscale) {
				form->hasscale = 1;
				form->scale = other->scale;
			}
			if (other->hasmode) {
				form->hasmode = 1;
				form->width = other->width;
				form->height = other->height;
				form->hasrefresh = other->hasrefresh;
				form->refresh = other->refresh;
			}
			if (other->hastransform) {
				form->hastransform = 1;
				form->transform = other->transform;
			}
			if (other->hastags) {
				form->hastags = 1;
				form->tags = other->tags;
			}
			if (other->hasmm) {
				form->hasmm = 1;
				form->mm = other->mm;
			}
			if (other->haswallpaper) {
				form->haswallpaper = 1;
				form->wallpaper = other->wallpaper;
			}
		}
	}
	return matched;
}

/* the wallpaper the output's monitor forms name; 0 when they name none, or one no form has */
int
monitorwallpaper(struct wlr_output *output, WallpaperForm *form)
{
	MonitorForm monitor;
	const WallpaperForm *wallpaper;

	monitorform(output, &monitor);
	if (!monitor.haswallpaper || !(wallpaper = wallpaperfind(monitor.wallpaper)))
		return 0;
	*form = *wallpaper;
	return 1;
}

/* the opacity of the last (opacity ...) form whose :apps match the app id; 1 when none does */
float
appopacity(const char *appid)
{
	const AppOpacity *entry;
	float opacity = 1;
	for (entry = opacities; entry < opacities + opacitycount; entry++) {
		if (appsmatch(entry->apps, appid))
			opacity = entry->value;
	}
	return opacity;
}

/* whether a (border ...) form's :apps match the layer namespace, which sc2 sets to the app id */
int
appborder(const char *appid)
{
	size_t index;
	for (index = 0; index < borderappcount; index++) {
		if (appsmatch(borderapps[index], appid))
			return 1;
	}
	return 0;
}

static int
comparenames(const void *first, const void *second)
{
	return strcmp((*(Monitor *const *)first)->wlr_output->name, (*(Monitor *const *)second)->wlr_output->name);
}

/* a line of text starting with prefix, or NULL */
static char *
findline(char *text, const char *prefix)
{
	char *line;
	for (line = text; line; line = strchr(line, '\n') ? strchr(line, '\n') + 1 : NULL) {
		if (!strncmp(line, prefix, strlen(prefix)))
			return line;
	}
	return NULL;
}

/* each monitor as forms to copy, then its modes */
static void
listmonitor(FILE *stream, struct wlr_output *output)
{
	struct wlr_output_mode *mode, *earlier;
	char identifier[256];
	int column = 10, length, repeated;

	identify(output, identifier, sizeof(identifier));
	fprintf(stream, "; (monitor :match \"%s\")\n", output->name);
	if (output->make || output->model || output->serial)
		fprintf(stream, "; (monitor :match \"%s\")\n", identifier);
	fputs(";   modes:", stream);
	wl_list_for_each(mode, &output->modes, link) {
		repeated = 0;
		wl_list_for_each(earlier, &output->modes, link) {
			if (earlier == mode)
				break;
			repeated |= earlier->width == mode->width && earlier->height == mode->height
					&& (earlier->refresh + 500) / 1000 == (mode->refresh + 500) / 1000;
		}
		if (repeated)
			continue;
		length = snprintf(NULL, 0, " %dx%d@%d", mode->width, mode->height, (mode->refresh + 500) / 1000);
		if (column + length > 96) {
			fputs("\n;         ", stream);
			column = 10;
		}
		fprintf(stream, " %dx%d@%d", mode->width, mode->height, (mode->refresh + 500) / 1000);
		column += length;
	}
	if (wl_list_empty(&output->modes))
		fputs(" none listed, so any \"WIDTHxHEIGHT\"", stream);
	fputc('\n', stream);
}

/* The monitors plugged in now, written between the markers in the user's config when they
 * changed. A config without the markers is left alone. */
void
listmonitors(void)
{
	char *old = piece_text_read(configpath, TEXTMAXIMUM), *begin, *end, *listing = NULL, *new;
	size_t listinglength = 0, before, after;
	Monitor *monitor, **sorted;
	FILE *stream;
	int count = 0, index = 0;

	if (!old || !(begin = findline(old, listbegin)) || !(begin = strchr(begin, '\n'))
			|| !(end = findline(++begin, listend))) {
		free(old);
		return;
	}
	wl_list_for_each(monitor, &monitors, link)
		count++;
	sorted = ecalloc((size_t)count + 1, sizeof(*sorted));
	wl_list_for_each(monitor, &monitors, link)
		sorted[index++] = monitor;
	qsort(sorted, (size_t)count, sizeof(*sorted), comparenames);
	if ((stream = open_memstream(&listing, &listinglength))) {
		for (index = 0; index < count; index++)
			listmonitor(stream, sorted[index]->wlr_output);
		fclose(stream);
	}
	before = (size_t)(begin - old);
	after = strlen(end);
	if (listing && ((size_t)(end - begin) != listinglength || memcmp(begin, listing, listinglength))) {
		new = ecalloc(before + listinglength + after + 1, 1);
		memcpy(new, old, before);
		memcpy(new + before, listing, listinglength);
		memcpy(new + before + listinglength, end, after);
		/* (hole oranger-config-async-fsync :tags (perf oranger) :sev polish) listmonitors writes oranger.conf without fsync to avoid blocking the compositor; move fsync to worker.c if power-loss durability is wanted. */
		if (replacefile(configpath, new, before + listinglength + after)) {
			free(configwritten);
			configwritten = new;
		} else {
			problem(NULL, "cannot list the monitors in the config");
			free(new);
		}
	}
	free(listing);
	free(sorted);
	free(old);
}

/* ~/.config/oranger/oranger.conf, made from the built-in one when missing */
static void
locateconfig(void)
{
	if (!forms_path("~/.config/oranger/oranger.conf", configpath, sizeof(configpath))) {
		problem(NULL, "the config's path does not fit");
		return;
	}
	if (access(configpath, F_OK) == 0)
		return;
	piece_parents_make(configpath, 0755);
	if (!piece_file_replace(configpath, defaultconfig, (size_t)(defaultconfigend - defaultconfig)))
		problem(NULL, "cannot write the default config");
}

static void
freeconfig(void)
{
	size_t index;
	for (index = 0; index < keycount; index++) {
		if (keys[index].function == spawn)
			free((void *)keys[index].argument.pointer);
	}
	for (index = 0; index < buttoncount; index++) {
		if (buttons[index].function == spawn)
			free((void *)buttons[index].argument.pointer);
	}
	free(keys);
	free(buttons);
	free(rules);
	free(monitorforms);
	free(opacities);
	free(borderapps);
	free(wallpaperforms);
	keys = NULL;
	buttons = NULL;
	rules = NULL;
	monitorforms = NULL;
	opacities = NULL;
	borderapps = NULL;
	wallpaperforms = NULL;
	keycount = buttoncount = rulecount = monitorformcount = opacitycount = borderappcount = wallpaperformcount = 0;
}

/* Reads a config file. A file that does not parse at all is no config, so it is closed. */
static forms_file *
readfile(const char *path)
{
	forms_file *file = forms_read(path);
	if (forms_problem(file))
		fprintf(stderr, "oranger: %s\n", forms_problem(file));
	if (forms_all(file)->length || !forms_problem(file))
		return file;
	forms_close(file);
	return NULL;
}

/* :font when it loads, else sc2's built-in Go Mono, as sc2 takes its font; said when it becomes the built-in one */
static void
takefont(void)
{
	static int taken;
	const char *path = text("look", "font");
	FontSource chosen = {.kind = FONT_BUILT_IN}, file = {.kind = FONT_FILE};
	Font font = {0};

	if (path && strlen(path) < sizeof(file.path)) {
		strcpy(file.path, path);
		if (font_load(&font, &file, 20, 120))
			chosen = file;
		font_close(&font);
	}
	if (chosen.kind == FONT_BUILT_IN && (!taken || fontsource.kind != FONT_BUILT_IN)) {
		if (path)
			fprintf(stderr, "oranger: no usable font at %s, so the built-in Go Mono; set :font in %s\n", path, configpath);
		else
			fprintf(stderr, "oranger: no :font, so the built-in Go Mono; set :font in %s\n", configpath);
	}
	fontsource = chosen;
	taken = 1;
}

static void
takeconfig(void)
{
	const forms_value *all = forms_all(userconfig);
	const char *schemepath = text("look", "theme");
	const MonitorForm *monitor;
	uint32_t index;

	int schemefound = schemepath && access(schemepath, F_OK) == 0;

	if (!schemefound || !base16_read(schemepath, scheme)) {
		if (schemefound)
			problem(NULL, "cannot read the scheme %s, so gruvbox-dark, built in, is used", schemepath);
		base16_read_text(defaultscheme, scheme);
	}
	setcolor(rootcolor, scheme[0x0]);
	setcolor(bordercolor, scheme[0x3]);
	setcolor(urgentcolor, scheme[0x8]);
	setcolor(focuscolor, scheme[0xD]);
	borderpixels = (unsigned int)integer("look", "border", 0, INT_MAX);
	takefont();
	cellheight = (uint32_t)integer("look", "cells", 6, 200);
	seticontheme(text("look", "icons"));

	readside(TrayLeft);
	readside(TrayRight);
	windowaspect = aspect();
	leastsidecells = integer("windows", "least-side", 0, 200);
	traytoggle = choose("tray", "toggle", toggles);
	trayfriction = MIN(1, MAX(0, number("tray", "friction")));
	trayclick = choose("tray", "click", trayclicks);
	trayopacity = (float)MIN(1, MAX(0, number("tray", "opacity")));
	nightlighttemperature = integer("nightlight", "temperature", 1000, 6600);

	followsmouse = choose("focus", "follows-mouse", yesno);
	idlewhenhidden = choose("focus", "idle-when-hidden", yesno);

	modkey = (uint32_t)choose("keyboard", "mod", modifiernames);
	xkb_rules = (struct xkb_rule_names){
		.model = text("keyboard", "model"),
		.layout = text("keyboard", "layout"),
		.variant = text("keyboard", "variant"),
		.options = text("keyboard", "options"),
	};
	repeat_rate = integer("keyboard", "repeat-rate", 0, INT_MAX);
	repeat_delay = integer("keyboard", "repeat-delay", 0, INT_MAX);

	tap_to_click = choose("pointer", "tap-to-click", yesno);
	button_map = choose("pointer", "tap-map", tapmaps);
	tap_and_drag = choose("pointer", "tap-and-drag", yesno);
	drag_lock = choose("pointer", "drag-lock", yesno);
	natural_scrolling = choose("pointer", "natural-scrolling", yesno);
	disable_while_typing = choose("pointer", "disable-while-typing", yesno);
	left_handed = choose("pointer", "left-handed", yesno);
	middle_button_emulation = choose("pointer", "middle-emulation", yesno);
	scroll_method = choose("pointer", "scroll", scrolls);
	click_method = choose("pointer", "click", clicks);
	acceleration_profile = choose("pointer", "acceleration", accelerations);
	acceleration_speed = number("pointer", "speed");
	send_events_mode = (uint32_t)choose("pointer", "events", eventmodes);

	for (index = 0; index < all->length; index++) {
		checkkeys(&all->items[index]);
		if (!strcmp(forms_kind(&all->items[index]), "bind"))
			readbind(&all->items[index]);
		else if (!strcmp(forms_kind(&all->items[index]), "assign"))
			readassign(&all->items[index]);
		else if (!strcmp(forms_kind(&all->items[index]), "monitor"))
			readmonitor(&all->items[index]);
		else if (!strcmp(forms_kind(&all->items[index]), "opacity"))
			readopacity(&all->items[index]);
		else if (!strcmp(forms_kind(&all->items[index]), "border"))
			readborder(&all->items[index]);
		else if (!strcmp(forms_kind(&all->items[index]), "wallpaper"))
			readwallpaper(&all->items[index]);
	}
	for (monitor = monitorforms; monitor < monitorforms + monitorformcount; monitor++) {
		if (monitor->haswallpaper && !wallpaperfind(monitor->wallpaper))
			problem(NULL, "(monitor :match \"%s\" ...) names the wallpaper %s, which no (wallpaper :name ...) has",
					monitor->match, monitor->wallpaper);
	}
}

/* At start: the user's config, else the built-in one. */
void
readconfig(void)
{
	defaults = forms_read_text("the built-in oranger.conf", defaultconfig);
	locateconfig();
	if (!(userconfig = readfile(configpath)))
		userconfig = forms_read_text("the built-in oranger.conf", defaultconfig);
	takeconfig();
	fflush(stdout);
}

/* :reload. A config that does not parse leaves the running one as it is. */
void
reload(const Arg *argument)
{
	forms_file *file = readfile(configpath);
	Client *client, *focused = focustop(selectedmonitor);

	if (!file)
		return;
	freeconfig();
	forms_close(userconfig);
	userconfig = file;
	takeconfig();

	wlr_scene_rect_set_color(root_background, rootcolor);
	wl_list_for_each(client, &clients, link) {
		client->opacity = appopacity(client_get_appid(client));
		setopacity(client);
		if (!client->isfullscreen)
			client->borderwidth = borderpixels;
		colorborder(client->border, client->isurgent ? urgentcolor
				: client == focused ? focuscolor : bordercolor);
		resize(client, client->geometry);
	}
	forgeticons();
	forgetdrawn();
	matchborders();
	configureinput();
	configuremonitors(); /* arranges each monitor */
	recolorall();
	drawlocks();
	watchconfig();
}

static void
unwatch(void)
{
	if (configwatchsource)
		wl_event_source_remove(configwatchsource);
	if (configwatch >= 0)
		close(configwatch);
	configwatchsource = NULL;
	configwatch = -1;
	watchedcount = 0;
}

/* whether the event is a change to a watched file, other than listmonitors' own write */
static int
watchedchange(const struct inotify_event *event)
{
	const WatchedFile *file;
	char *text;
	int own;

	if (!event->len)
		return 0;
	for (file = watchedfiles; file < watchedfiles + watchedcount; file++) {
		if (file->watch != event->wd || strcmp(strrchr(file->path, '/') + 1, event->name))
			continue;
		if (!file->isconfig || !configwritten || !(text = piece_text_read(file->path, TEXTMAXIMUM)))
			return 1;
		own = !strcmp(text, configwritten);
		free(text);
		return !own;
	}
	return 0;
}

static int
configchanged(int descriptor, uint32_t mask, void *data)
{
	char events[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
	const struct inotify_event *event;
	ssize_t length;
	char *at;
	int changed = 0;

	while ((length = read(descriptor, events, sizeof(events))) > 0) {
		for (at = events; at < events + length; at += sizeof(*event) + event->len) {
			event = (const struct inotify_event *)at;
			changed |= watchedchange(event);
		}
	}
	if (changed)
		reload(NULL);
	return 0;
}

static void
watchfile(const char *path, int isconfig)
{
	WatchedFile file = { .isconfig = isconfig };
	char folder[PATH_MAX];
	size_t index;

	if (path[0] != '/')
		return; /* a built-in file's name */
	if (!realpath(path, file.path))
		snprintf(file.path, sizeof(file.path), "%s", path);
	for (index = 0; index < watchedcount; index++) {
		if (!strcmp(watchedfiles[index].path, file.path))
			return;
	}
	snprintf(folder, sizeof(folder), "%s", file.path);
	strrchr(folder, '/')[1] = '\0';
	/* a missing folder is a missing file, which is no problem */
	if ((file.watch = inotify_add_watch(configwatch, folder, IN_CLOSE_WRITE | IN_MOVED_TO | IN_ONLYDIR)) < 0) {
		if (errno != ENOENT)
			fprintf(stderr, "oranger: cannot watch %s, so a change to %s needs :reload\n", folder, path);
		return;
	}
	watchedfiles = erealloc(watchedfiles, (watchedcount + 1) * sizeof(*watchedfiles));
	watchedfiles[watchedcount++] = file;
}

/* The config file and every file it read with from: a change to one is a :reload. Watched
 * again after each reload, since the files a from names may have changed. */
void
watchconfig(void)
{
	const char *source;
	uint32_t index;

	unwatch();
	if ((configwatch = inotify_init1(IN_NONBLOCK | IN_CLOEXEC)) < 0) {
		problem(NULL, "cannot watch it, so only :reload reads it again");
		return;
	}
	watchfile(configpath, 1);
	for (index = 0; (source = forms_source(userconfig, index)); index++)
		watchfile(source, 0);
	configwatchsource = wl_event_loop_add_fd(event_loop, configwatch, WL_EVENT_READABLE, configchanged, NULL);
}

void
closeconfig(void)
{
	unwatch();
	free(watchedfiles);
	free(configwritten);
}
