/* See LICENSE file for copyright and license details. */
#include <limits.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <linux/input-event-codes.h>
#include "oranger.h"
#include "base16.h"
#include "forms.h"

/* a file built into the binary, \0 ended; the path is from the Makefile's folder */
#define EMBED(NAME, PATH) \
	__asm__(".section .rodata\n.global " #NAME "\n" #NAME ":\n.incbin \"" PATH "\"\n.byte 0\n.previous\n"); \
	extern const char NAME[]

/* written out when the user has none, and the value of every key the user leaves out */
EMBED(defaultconfig, "oranger.conf");
/* for when the configured scheme cannot be read */
EMBED(defaultscheme, "../vendor/base16/gruvbox-dark.yaml");

enum { ArgumentNone, ArgumentProgram, ArgumentTag, ArgumentPlace, ArgumentSide, ArgumentConsole, ArgumentDrag };

typedef struct {
	const char *name;
	void (*function)(const Arg *);
	void (*stepfunction)(const Arg *); /* for a signed argument, +1 or -1 */
	int argument;
} Action;

typedef struct {
	const char *name;
	int value;
} Choice;

static const Action actions[] = {
	{ "run",          spawn,            NULL,      ArgumentProgram },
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
	{ "vt",           chvt,             NULL,      ArgumentConsole },
	{ "reload",       reload,           NULL,      ArgumentNone },
	{ "quit",         quit,             NULL,      ArgumentNone },
	{ "drag",         moveresize,       NULL,      ArgumentDrag },
};

/* each kind, then its keys */
static const char *const knownkeys[][14] = {
	{ "look", "theme", "border" },
	{ "focus", "follows-mouse", "idle-when-hidden" },
	{ "keyboard", "mod", "layout", "variant", "options", "model", "repeat-rate", "repeat-delay" },
	{ "pointer", "tap-to-click", "tap-map", "tap-and-drag", "drag-lock", "natural-scrolling",
		"disable-while-typing", "left-handed", "middle-emulation", "scroll", "click",
		"acceleration", "speed", "events" },
	{ "assign", "app", "title", "tag" },
	{ "bind", "keys", "button" },
};

static const Choice yesno[] = { { "no", 0 }, { "yes", 1 }, { NULL, 0 } };
static const Choice modifiernames[] = {
	{ "super", WLR_MODIFIER_LOGO }, { "alt", WLR_MODIFIER_ALT },
	{ "ctrl", WLR_MODIFIER_CTRL }, { "shift", WLR_MODIFIER_SHIFT }, { NULL, 0 } };
static const Choice buttonnames[] = {
	{ "left", BTN_LEFT }, { "right", BTN_RIGHT }, { "middle", BTN_MIDDLE }, { NULL, 0 } };
static const Choice sides[] = {
	{ "left", WLR_DIRECTION_LEFT }, { "right", WLR_DIRECTION_RIGHT }, { NULL, 0 } };
static const Choice drags[] = { { "move", CurMove }, { "resize", CurResize }, { NULL, 0 } };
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
static const Choice eventmodes[] = {
	{ "on", LIBINPUT_CONFIG_SEND_EVENTS_ENABLED }, { "off", LIBINPUT_CONFIG_SEND_EVENTS_DISABLED },
	{ "off-with-mouse", LIBINPUT_CONFIG_SEND_EVENTS_DISABLED_ON_EXTERNAL_MOUSE }, { NULL, 0 } };

const float fullscreen_background[] = {0.0f, 0.0f, 0.0f, 1.0f};
const MonitorRule monitorrules[] = { { NULL, 1, WL_OUTPUT_TRANSFORM_NORMAL, -1, -1 } };
const size_t monitorrulecount = LENGTH(monitorrules);

int followsmouse;
int idlewhenhidden;
unsigned int borderpixels;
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

static forms_file *defaults;   /* the built-in oranger.conf */
static forms_file *userconfig; /* its text backs xkb_rules, rules and run's programs */
static char configpath[PATH_MAX];
static uint32_t modkey;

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

static const Choice *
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

/* the user's value when it is a number, else the built-in one */
static double
number(const char *kind, const char *key)
{
	const forms_value *value = field(userconfig, kind, key);
	char *end;
	double result;
	if (value && value->type != FORMS_LIST) {
		result = strtod(value->text, &end);
		if (*value->text && !*end)
			return result;
	}
	if (value)
		problem(NULL, "(%s :%s ...) is not a number", kind, key);
	return strtod(field(defaults, kind, key)->text, NULL);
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

static void
setcolor(float color[4], uint32_t rgba)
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

/* An action list, (:tab +1): the action, the function its argument picks, and the argument. */
static const Action *
readaction(const forms_value *form, const forms_value *list, void (**function)(const Arg *), Arg *argument)
{
	const Action *action;
	const forms_value *items = list->items;
	const Choice *choice;
	const char *word, **program;
	char *end;
	long value;
	uint32_t index;

	if (!list->length || items[0].type != FORMS_SYMBOL || items[0].text[0] != ':') {
		problem(form, "the action list does not start with an action, like (:close)");
		return NULL;
	}
	for (action = actions; action < END(actions) && strcmp(action->name, items[0].text + 1); action++)
		;
	if (action == END(actions)) {
		problem(form, "no such action %s", items[0].text);
		return NULL;
	}
	*function = action->function;
	*argument = (Arg){0};
	if (action->argument == ArgumentNone) {
		if (list->length == 1)
			return action;
		problem(form, "%s takes nothing more", items[0].text);
		return NULL;
	}
	if (action->argument == ArgumentProgram) {
		for (index = 1; index < list->length && items[index].type != FORMS_LIST; index++)
			;
		if (list->length < 2 || index < list->length) {
			problem(form, "%s takes a program, then its arguments, as text", items[0].text);
			return NULL;
		}
		program = ecalloc(list->length, sizeof(*program));
		for (index = 1; index < list->length; index++)
			program[index - 1] = items[index].text;
		argument->pointer = program;
		return action;
	}
	if (list->length != 2 || items[1].type == FORMS_LIST) {
		problem(form, "%s takes one argument", items[0].text);
		return NULL;
	}
	word = items[1].text;
	value = strtol(word, &end, 10);
	switch (action->argument) {
	case ArgumentTag:
		if (*end || value < 1 || value > TAGCOUNT)
			break;
		argument->unsignedinteger = 1u << (value - 1);
		return action;
	case ArgumentConsole:
		if (*end || value < 1 || value > 12)
			break;
		argument->unsignedinteger = (uint32_t)value;
		return action;
	case ArgumentPlace:
		if (*end || value == 0)
			break;
		if (word[0] == '+' || word[0] == '-')
			*function = action->stepfunction;
		argument->integer = (int)value;
		return action;
	case ArgumentSide:
	case ArgumentDrag:
		if (!(choice = findchoice(action->argument == ArgumentSide ? sides : drags, word)))
			break;
		argument->unsignedinteger = (uint32_t)choice->value;
		return action;
	}
	problem(form, "%s cannot take %s", items[0].text, word);
	return NULL;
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
	if (action->argument == ArgumentProgram)
		free((void *)argument.pointer);
}

/* (assign :app "TEXT" :title "TEXT" :tag N) */
static void
readassign(const forms_value *form)
{
	const char *app = forms_field_text(userconfig, form, "app");
	const char *title = forms_field_text(userconfig, form, "title");
	const char *tagtext = forms_field_text(userconfig, form, "tag");
	char *end;
	long tagnumber = strtol(tagtext, &end, 10);

	if (!*app && !*title) {
		problem(form, "needs :app or :title");
	} else if (!*tagtext || *end || tagnumber < 1 || tagnumber > TAGCOUNT) {
		problem(form, ":tag needs a number from 1 to %d", TAGCOUNT);
	} else {
		rules = erealloc(rules, (rulecount + 1) * sizeof(*rules));
		rules[rulecount++] = (Rule){ *app ? app : NULL, *title ? title : NULL, 1u << (tagnumber - 1) };
	}
}

/* $XDG_CONFIG_HOME/oranger/oranger.conf, made from the built-in one when missing */
static void
locateconfig(void)
{
	const char *home = getenv("XDG_CONFIG_HOME");
	char *slash;
	FILE *stream;

	if (home && home[0] == '/')
		snprintf(configpath, sizeof(configpath), "%s/oranger/oranger.conf", home);
	else
		snprintf(configpath, sizeof(configpath), "%s/.config/oranger/oranger.conf", getenv("HOME"));
	if (access(configpath, F_OK) == 0)
		return;
	for (slash = strchr(configpath + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
		*slash = '\0';
		mkdir(configpath, 0755);
		*slash = '/';
	}
	if (!(stream = fopen(configpath, "w")) || fputs(defaultconfig, stream) == EOF)
		problem(NULL, "cannot write the default config");
	if (stream)
		fclose(stream);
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
	keys = NULL;
	buttons = NULL;
	rules = NULL;
	keycount = buttoncount = rulecount = 0;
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

static void
takeconfig(void)
{
	const forms_value *all = forms_all(userconfig);
	const char *scheme = text("look", "theme");
	uint32_t palette[16], index;

	if (!base16_read(scheme, palette)) {
		problem(NULL, "cannot read the scheme %s, so gruvbox-dark, built in, is used", scheme);
		base16_read_text(defaultscheme, palette);
	}
	setcolor(rootcolor, palette[0x0]);
	setcolor(bordercolor, palette[0x3]);
	setcolor(urgentcolor, palette[0x8]);
	setcolor(focuscolor, palette[0xD]);
	borderpixels = (unsigned int)MAX(0, (int)number("look", "border"));

	followsmouse = choose("focus", "follows-mouse", yesno);
	idlewhenhidden = choose("focus", "idle-when-hidden", yesno);

	modkey = (uint32_t)choose("keyboard", "mod", modifiernames);
	xkb_rules = (struct xkb_rule_names){
		.model = text("keyboard", "model"),
		.layout = text("keyboard", "layout"),
		.variant = text("keyboard", "variant"),
		.options = text("keyboard", "options"),
	};
	repeat_rate = (int)number("keyboard", "repeat-rate");
	repeat_delay = (int)number("keyboard", "repeat-delay");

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
}

/* :reload. A config that does not parse leaves the running one as it is. */
void
reload(const Arg *argument)
{
	forms_file *file = readfile(configpath);
	Client *client, *focused = focustop(selectedmonitor);
	Monitor *monitor;

	if (!file)
		return;
	freeconfig();
	forms_close(userconfig);
	userconfig = file;
	takeconfig();

	wlr_scene_rect_set_color(root_background, rootcolor);
	wl_list_for_each(client, &clients, link) {
		if (!client->isfullscreen)
			client->borderwidth = borderpixels;
		client_set_border_color(client, client->isurgent ? urgentcolor
				: client == focused ? focuscolor : bordercolor);
		resize(client, client->geometry);
	}
	wl_list_for_each(monitor, &monitors, link)
		arrange(monitor);
	configureinput();
}
