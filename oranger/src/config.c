/* See LICENSE file for copyright and license details. */
#include <unistd.h>
#include <lauxlib.h>
#include <lualib.h>

#include "oranger.h"
#include "client.h"

#define CLIENT_MT   "oranger.client"
#define MONITOR_MT  "oranger.monitor"
#define DISPATCH_MT "oranger.dispatch"
/* where the shipped oranger.lua lands; the Makefile passes it from PREFIX */
#ifndef SYSCONF
#define SYSCONF     "/usr/local/share/oranger"
#endif
#define SYSCONFIG   SYSCONF "/oranger.lua"

/* an action with its argument already coerced */
typedef struct {
	const Action *action;
	Arg argument;
} Dispatch;

lua_State *lua;

static int basemodules = LUA_NOREF;  /* package.loaded as luaL_openlibs left it */

void
luacall(int reference)
{
	if (!lua || reference == LUA_NOREF)
		return;
	lua_rawgeti(lua, LUA_REGISTRYINDEX, reference);
	if (lua_pcall(lua, 0, 0, 0) != LUA_OK) {
		fprintf(stderr, "oranger: %s\n", lua_tostring(lua, -1));
		lua_pop(lua, 1);
	}
}

void
luadrop(int reference)
{
	if (lua && reference != LUA_NOREF)
		luaL_unref(lua, LUA_REGISTRYINDEX, reference);
}

/* a Lua window is a pointer, checked against the list on every access so a
 * stale one errors instead of reading freed memory */
static Client *
checkclient(lua_State *stack, int index)
{
	Client **handle = luaL_checkudata(stack, index, CLIENT_MT), *client;

	wl_list_for_each(client, &clients, link)
		if (client == *handle)
			return client;
	luaL_error(stack, "that window is gone");
	return NULL;
}

void
pushclient(lua_State *stack, Client *client)
{
	Client **handle;

	if (!client) {
		lua_pushnil(stack);
		return;
	}
	handle = lua_newuserdatauv(stack, sizeof(*handle), 0);
	*handle = client;
	luaL_setmetatable(stack, CLIENT_MT);
}

static int
l_client_focus(lua_State *stack)
{
	Client *client = checkclient(stack, 1);
	if (client->monitor)
		selectedmonitor = client->monitor;
	focusclient(client, 1);
	return 0;
}

static int
l_client_kill(lua_State *stack)
{
	client_send_close(checkclient(stack, 1));
	return 0;
}

/* one resize for a whole rectangle, not four */
static int
l_client_place(lua_State *stack)
{
	Client *client = checkclient(stack, 1);
	struct wlr_box box;

	box.x = (int)luaL_checkinteger(stack, 2);
	box.y = (int)luaL_checkinteger(stack, 3);
	box.width = (int)luaL_checkinteger(stack, 4);
	box.height = (int)luaL_checkinteger(stack, 5);
	resize(client, box, 0);
	return 0;
}

/* off until the next arrange */
static int
l_client_hide(lua_State *stack)
{
	Client *client = checkclient(stack, 1);

	wlr_scene_node_set_enabled(&client->scene->node, 0);
	client_set_suspended(client, 1);
	return 0;
}

static int
l_client_raise(lua_State *stack)
{
	wlr_scene_node_raise_to_top(&checkclient(stack, 1)->scene->node);
	return 0;
}

/* every push makes a new handle, so compare what they point at */
static int
l_handle_eq(lua_State *stack)
{
	void **first = lua_touserdata(stack, 1), **second = lua_touserdata(stack, 2);
	int same = lua_getmetatable(stack, 1) && lua_getmetatable(stack, 2)
			&& lua_rawequal(stack, -1, -2);

	lua_pushboolean(stack, same && *first == *second);
	return 1;
}

static int
l_client_tostring(lua_State *stack)
{
	Client *client = checkclient(stack, 1);
	lua_pushfstring(stack, "window(%s: %s)", client_get_appid(client), client_get_title(client));
	return 1;
}

static int
l_client_index(lua_State *stack)
{
	Client *client = checkclient(stack, 1);
	const char *key = luaL_checkstring(stack, 2);

	/* the ext-foreign-toplevel id */
	if (!strcmp(key, "id"))         lua_pushstring(stack, client->foreign ? client->foreign->identifier : NULL);
	else if (!strcmp(key, "appid")) lua_pushstring(stack, client_get_appid(client));
	else if (!strcmp(key, "title")) lua_pushstring(stack, client_get_title(client));
	else if (!strcmp(key, "tags"))  lua_pushinteger(stack, client->tags);
	else if (!strcmp(key, "floating"))   lua_pushboolean(stack, client->isfloating);
	else if (!strcmp(key, "fullscreen")) lua_pushboolean(stack, client->isfullscreen);
	else if (!strcmp(key, "urgent"))     lua_pushboolean(stack, client->isurgent);
	else if (!strcmp(key, "x"))      lua_pushinteger(stack, client->geometry.x);
	else if (!strcmp(key, "y"))      lua_pushinteger(stack, client->geometry.y);
	else if (!strcmp(key, "width"))  lua_pushinteger(stack, client->geometry.width);
	else if (!strcmp(key, "height")) lua_pushinteger(stack, client->geometry.height);
	else if (!strcmp(key, "focused")) lua_pushboolean(stack, client == focustop(selectedmonitor));
	else if (!strcmp(key, "visible")) lua_pushboolean(stack, VISIBLEON(client, client->monitor));
	else if (!strcmp(key, "monitor"))
		lua_pushstring(stack, client->monitor ? client->monitor->wlr_output->name : NULL);
	else if (!strcmp(key, "borderpx")) lua_pushinteger(stack, client->borderwidth);
	else if (!strcmp(key, "focus")) lua_pushcfunction(stack, l_client_focus);
	else if (!strcmp(key, "kill"))  lua_pushcfunction(stack, l_client_kill);
	else if (!strcmp(key, "place")) lua_pushcfunction(stack, l_client_place);
	else if (!strcmp(key, "hide"))  lua_pushcfunction(stack, l_client_hide);
	else if (!strcmp(key, "raise")) lua_pushcfunction(stack, l_client_raise);
	else lua_pushnil(stack);
	return 1;
}

static int
l_client_newindex(lua_State *stack)
{
	Client *client = checkclient(stack, 1);
	const char *key = luaL_checkstring(stack, 2);
	struct wlr_box box = client->geometry;

	if (!strcmp(key, "tags")) {
		client->tags = (uint32_t)luaL_checkinteger(stack, 3);
		focusclient(focustop(selectedmonitor), 1);
		arrange(client->monitor);
		printstatus();
		return 0;
	}
	if (!strcmp(key, "floating")) {
		setfloating(client, lua_toboolean(stack, 3));
		return 0;
	}
	if (!strcmp(key, "fullscreen")) {
		setfullscreen(client, lua_toboolean(stack, 3));
		return 0;
	}
	if (!strcmp(key, "borderpx")) {
		client->borderwidth = (unsigned int)luaL_checkinteger(stack, 3);
		resize(client, client->geometry, 0);
		return 0;
	}
	if (!strcmp(key, "bordercolor")) {
		float color[4];
		tocolor(stack, 3, color);
		client_set_border_color(client, color);
		return 0;
	}
	/* geometry only holds while the window floats */
	if (!strcmp(key, "x"))           box.x = (int)luaL_checkinteger(stack, 3);
	else if (!strcmp(key, "y"))      box.y = (int)luaL_checkinteger(stack, 3);
	else if (!strcmp(key, "width"))  box.width = (int)luaL_checkinteger(stack, 3);
	else if (!strcmp(key, "height")) box.height = (int)luaL_checkinteger(stack, 3);
	else return luaL_error(stack, "a window has no '%s' to set", key);

	resize(client, box, 1);
	return 0;
}

static int
l_focused(lua_State *stack)
{
	pushclient(stack, focustop(selectedmonitor));
	return 1;
}

/* every window, in tiling order */
static int
l_clients(lua_State *stack)
{
	Client *client;
	int count = 0;

	lua_newtable(stack);
	wl_list_for_each(client, &clients, link) {
		pushclient(stack, client);
		lua_rawseti(stack, -2, ++count);
	}
	return 1;
}

/* a handle, not a snapshot, so nmaster and mfact can be set outright */
static Monitor *
checkmonitor(lua_State *stack, int index)
{
	Monitor **handle = luaL_checkudata(stack, index, MONITOR_MT), *monitor;

	wl_list_for_each(monitor, &monitors, link)
		if (monitor == *handle)
			return monitor;
	luaL_error(stack, "that monitor is gone");
	return NULL;
}

void
pushmonitor(lua_State *stack, Monitor *monitor)
{
	Monitor **handle;

	if (!monitor) {
		lua_pushnil(stack);
		return;
	}
	handle = lua_newuserdatauv(stack, sizeof(*handle), 0);
	*handle = monitor;
	luaL_setmetatable(stack, MONITOR_MT);
}

static int
l_monitor_index(lua_State *stack)
{
	Monitor *monitor = checkmonitor(stack, 1);
	const char *key = luaL_checkstring(stack, 2);

	if (!strcmp(key, "name"))         lua_pushstring(stack, monitor->wlr_output->name);
	else if (!strcmp(key, "tags"))    lua_pushinteger(stack, monitor->tagset[monitor->selectedtags]);
	else if (!strcmp(key, "layout"))  lua_pushstring(stack, monitor->layout[monitor->selectedlayout]->name);
	else if (!strcmp(key, "nmaster")) lua_pushinteger(stack, monitor->mastercount);
	else if (!strcmp(key, "mfact"))   lua_pushnumber(stack, monitor->masterfactor);
	else if (!strcmp(key, "focused")) lua_pushboolean(stack, monitor == selectedmonitor);
	else if (!strcmp(key, "x"))       lua_pushinteger(stack, monitor->geometry.x);
	else if (!strcmp(key, "y"))       lua_pushinteger(stack, monitor->geometry.y);
	else if (!strcmp(key, "width"))   lua_pushinteger(stack, monitor->geometry.width);
	else if (!strcmp(key, "height"))  lua_pushinteger(stack, monitor->geometry.height);
	/* the window area: the monitor minus layer-shell struts */
	else if (!strcmp(key, "wx"))      lua_pushinteger(stack, monitor->windowarea.x);
	else if (!strcmp(key, "wy"))      lua_pushinteger(stack, monitor->windowarea.y);
	else if (!strcmp(key, "wwidth"))  lua_pushinteger(stack, monitor->windowarea.width);
	else if (!strcmp(key, "wheight")) lua_pushinteger(stack, monitor->windowarea.height);
	else lua_pushnil(stack);
	return 1;
}

static int
l_monitor_newindex(lua_State *stack)
{
	Monitor *monitor = checkmonitor(stack, 1);
	const char *key = luaL_checkstring(stack, 2);

	if (!strcmp(key, "nmaster")) {
		monitor->mastercount = MAX(0, (int)luaL_checkinteger(stack, 3));
	} else if (!strcmp(key, "mfact")) {
		float factor = (float)luaL_checknumber(stack, 3);
		monitor->masterfactor = factor < 0.05f ? 0.05f : factor > 0.95f ? 0.95f : factor;
	} else {
		return luaL_error(stack, "a monitor has no '%s' to set", key);
	}
	arrange(monitor);
	printstatus();
	return 0;
}

static int
l_monitor_tostring(lua_State *stack)
{
	lua_pushfstring(stack, "monitor(%s)", checkmonitor(stack, 1)->wlr_output->name);
	return 1;
}

static int
l_monitor(lua_State *stack)
{
	pushmonitor(stack, selectedmonitor);
	return 1;
}

static int
l_monitors(lua_State *stack)
{
	Monitor *monitor;
	int count = 0;

	lua_newtable(stack);
	wl_list_for_each(monitor, &monitors, link) {
		pushmonitor(stack, monitor);
		lua_rawseti(stack, -2, ++count);
	}
	return 1;
}

static int
l_arrange(lua_State *stack)
{
	Monitor *monitor = lua_isnoneornil(stack, 1) ? selectedmonitor : checkmonitor(stack, 1);

	if (inlayout)
		return luaL_error(stack, "a layout cannot arrange");
	if (monitor)
		arrange(monitor);
	return 0;
}

static int
l_layouts(lua_State *stack)
{
	const Layout *layout;
	int count = 0, index;

	lua_newtable(stack);
	for (layout = layouts; layout < layouts + layoutcount; layout++) {
		lua_pushstring(stack, layout->name);
		lua_rawseti(stack, -2, ++count);
	}
	for (index = 0; index < lualayoutcount; index++) {
		lua_pushstring(stack, lualayoutnames[index]);
		lua_rawseti(stack, -2, ++count);
	}
	return 1;
}

static int
l_monitor_rule(lua_State *stack)
{
	const char *name = lua_isnoneornil(stack, 1) ? "" : luaL_checkstring(stack, 1);
	MonRule *grown;

	luaL_checktype(stack, 2, LUA_TTABLE);
	if (strlen(name) >= sizeof(luamonitorrules->name))
		return luaL_error(stack, "monitor name '%s' is too long", name);
	if (!(grown = realloc(luamonitorrules, (luamonitorrulecount + 1) * sizeof(*luamonitorrules))))
		die("monitor_rule:");
	luamonitorrules = grown;
	strcpy(luamonitorrules[luamonitorrulecount].name, name);
	lua_pushvalue(stack, 2);
	luamonitorrules[luamonitorrulecount].reference = luaL_ref(stack, LUA_REGISTRYINDEX);
	luamonitorrulecount++;
	return 0;
}

static int
l_env(lua_State *stack)
{
	setenv(luaL_checkstring(stack, 1), luaL_checkstring(stack, 2), 1);
	return 0;
}

static int
l_window_rule(lua_State *stack)
{
	WindowRule *rule, *grown;
	const char *pattern;

	luaL_checktype(stack, 1, LUA_TTABLE);
	luaL_checktype(stack, 2, LUA_TTABLE);
	if (!(grown = realloc(luawindowrules, (luawindowrulecount + 1) * sizeof(*luawindowrules))))
		die("window_rule:");
	luawindowrules = grown;
	rule = &luawindowrules[luawindowrulecount];
	memset(rule, 0, sizeof(*rule));

	lua_pushvalue(stack, 1);
	if (field(stack, "class")) {
		pattern = luaL_checkstring(stack, -1);
		if (regcomp(&rule->id, pattern, REG_EXTENDED | REG_NOSUB))
			return luaL_error(stack, "bad class pattern '%s'", pattern);
		rule->hasid = 1;
		lua_pop(stack, 1);
	}
	if (field(stack, "title")) {
		pattern = luaL_checkstring(stack, -1);
		if (regcomp(&rule->title, pattern, REG_EXTENDED | REG_NOSUB)) {
			if (rule->hasid)
				regfree(&rule->id);
			return luaL_error(stack, "bad title pattern '%s'", pattern);
		}
		rule->hastitle = 1;
		lua_pop(stack, 1);
	}
	lua_pop(stack, 1);
	if (!rule->hasid && !rule->hastitle) {
		return luaL_error(stack, "a window rule needs a class or a title to match");
	}

	lua_pushvalue(stack, 2);
	rule->reference = luaL_ref(stack, LUA_REGISTRYINDEX);
	luawindowrulecount++;
	return 0;
}

static int
l_layout(lua_State *stack)
{
	const char *name = luaL_checkstring(stack, 1);
	int index;

	luaL_checktype(stack, 2, LUA_TFUNCTION);
	for (index = 0; index < lualayoutcount; index++)
		if (!strcmp(lualayoutnames[index], name))
			break;
	if (index == lualayoutcount) {
		const Layout *layout;
		for (layout = layouts; layout < layouts + layoutcount; layout++)
			if (!strcmp(layout->name, name))
				return luaL_error(stack, "'%s' is a built-in layout", name);
		if (lualayoutcount == MAXLUALAYOUTS)
			return luaL_error(stack, "no room for more layouts");
		if (strlen(name) >= sizeof(lualayoutnames[0]))
			return luaL_error(stack, "layout name '%s' is too long", name);
		strcpy(lualayoutnames[index], name);
		lualayouts[index].name = lualayoutnames[index];
		lualayouts[index].symbol = lualayoutnames[index];
		lualayouts[index].arrange = luaarrange;
		lualayoutcount++;
	} else {
		luadrop(lualayoutreferences[index]);
	}
	lua_pushvalue(stack, 2);
	lualayoutreferences[index] = luaL_ref(stack, LUA_REGISTRYINDEX);
	return 0;
}

/* turn one Lua value into the Arg the action expects */
static int
coerce(lua_State *stack, const Action *action, int index, Arg *argument)
{
	const Layout *layout;
	const char **arguments;
	int count, entry;

	switch (action->kind) {
	case ARG_NONE:
		*argument = (Arg){0};
		return 1;
	case ARG_I:
		argument->integer = (int)luaL_checkinteger(stack, index);
		return 1;
	case ARG_UI:
		argument->unsignedinteger = (uint32_t)luaL_checkinteger(stack, index);
		return 1;
	case ARG_TAG:
		/* counted from 1; 0 is all tags, negative the previous set */
		count = (int)luaL_checkinteger(stack, index);
		argument->unsignedinteger = count < 0 ? 0 : count == 0 ? ~0u : (uint32_t)1 << (count - 1);
		return 1;
	case ARG_F:
		argument->fraction = (float)luaL_checknumber(stack, index);
		return 1;
	case ARG_LAYOUT:
		if (lua_isnoneornil(stack, index)) {
			*argument = (Arg){0};   /* no layout means toggle */
			return 1;
		}
		{
			const char *want = luaL_checkstring(stack, index);
			for (layout = layouts; layout < layouts + layoutcount; layout++) {
				if (!strcmp(layout->name, want)) {
					argument->pointer = layout;
					return 1;
				}
			}
			for (entry = 0; entry < lualayoutcount; entry++) {
				if (!strcmp(lualayoutnames[entry], want)) {
					argument->pointer = &lualayouts[entry];
					return 1;
				}
			}
		}
		return luaL_error(stack, "no layout named '%s'", lua_tostring(stack, index));
	case ARG_CMD:
		/* a string goes through a shell; a table is a literal argv */
		if (lua_istable(stack, index)) {
			count = (int)lua_rawlen(stack, index);
			arguments = keep(calloc(count + 1, sizeof(*arguments)));
			for (entry = 0; entry < count; entry++) {
				lua_rawgeti(stack, index, entry + 1);
				arguments[entry] = keep(strdup(luaL_checkstring(stack, -1)));
				lua_pop(stack, 1);
			}
		} else {
			arguments = keep(calloc(4, sizeof(*arguments)));
			arguments[0] = "/bin/sh";
			arguments[1] = "-c";
			arguments[2] = keep(strdup(luaL_checkstring(stack, index)));
		}
		argument->pointer = arguments;
		return 1;
	}
	return luaL_error(stack, "unknown argument kind");
}

/* calling a dispatcher runs it, so a Lua bind can chain several */
static int
l_dispatch_call(lua_State *stack)
{
	Dispatch *dispatch = luaL_checkudata(stack, 1, DISPATCH_MT);
	dispatch->action->function(&dispatch->argument);
	return 0;
}

static int
l_dispatch(lua_State *stack)
{
	const Action *action = lua_touserdata(stack, lua_upvalueindex(1));
	Dispatch *dispatch;
	Arg argument;

	/* coerce first: the new userdata would land at index 1 */
	coerce(stack, action, 1, &argument);
	dispatch = lua_newuserdatauv(stack, sizeof(*dispatch), 0);
	dispatch->action = action;
	dispatch->argument = argument;
	luaL_setmetatable(stack, DISPATCH_MT);
	return 1;
}

/* "#rrggbb", "#rrggbbaa", or an integer 0xRRGGBBAA */
int
tocolor(lua_State *stack, int index, float out[4])
{
	unsigned long value;
	const char *text;
	char *end;
	size_t length;

	if (lua_isnumber(stack, index)) {
		value = (unsigned long)lua_tointeger(stack, index);
		length = 8;
	} else {
		text = luaL_checkstring(stack, index);
		if (*text == '#')
			text++;
		length = strlen(text);
		if (length != 6 && length != 8)
			return luaL_error(stack, "color '%s' is not #rrggbb or #rrggbbaa", text);
		value = strtoul(text, &end, 16);
		if (*end)
			return luaL_error(stack, "color '%s' is not hex", text);
		if (length == 6)
			value = (value << 8) | 0xff;
	}
	out[0] = ((value >> 24) & 0xff) / 255.0f;
	out[1] = ((value >> 16) & 0xff) / 255.0f;
	out[2] = ((value >> 8) & 0xff) / 255.0f;
	out[3] = (value & 0xff) / 255.0f;
	return 1;
}

/* push one field of the table on top of the stack, if it is there */
int
field(lua_State *stack, const char *key)
{
	if (lua_getfield(stack, -1, key) == LUA_TNIL) {
		lua_pop(stack, 1);
		return 0;
	}
	return 1;
}

static void
getbool(lua_State *stack, const char *key, int *out)
{
	if (field(stack, key)) {
		*out = lua_toboolean(stack, -1);
		lua_pop(stack, 1);
	}
}

static void
getint(lua_State *stack, const char *key, int *out)
{
	if (field(stack, key)) {
		*out = (int)luaL_checkinteger(stack, -1);
		lua_pop(stack, 1);
	}
}

static void
getcolor(lua_State *stack, const char *key, float out[4])
{
	if (field(stack, key)) {
		tocolor(stack, -1, out);
		lua_pop(stack, 1);
	}
}

/* a libinput enum, read as a word */
static void
getenum(lua_State *stack, const char *key, const char *names[], const int values[], void *out)
{
	const char *word;
	int index;

	if (!field(stack, key))
		return;
	word = luaL_checkstring(stack, -1);
	for (index = 0; names[index]; index++) {
		if (!strcmp(names[index], word)) {
			*(int *)out = values[index];
			lua_pop(stack, 1);
			return;
		}
	}
	luaL_error(stack, "'%s' is not a valid %s", word, key);
}

/* extended regexes on app-id or title; a bad one is skipped, not fatal */
static void
patload(lua_State *stack, const char *key, Patterns *patterns)
{
	const char *pattern;
	regex_t *grown;
	int count, index;

	patclear(patterns);
	if (!field(stack, key))
		return;
	luaL_checktype(stack, -1, LUA_TTABLE);
	count = (int)lua_rawlen(stack, -1);
	if (count && !(patterns->expressions = calloc(count, sizeof(*patterns->expressions))))
		die("patload:");
	for (index = 0; index < count; index++) {
		lua_rawgeti(stack, -1, index + 1);
		pattern = luaL_checkstring(stack, -1);
		if (regcomp(&patterns->expressions[patterns->count], pattern, REG_EXTENDED | REG_NOSUB) == 0)
			patterns->count++;
		else
			fprintf(stderr, "oranger: %s: bad pattern '%s', skipped\n", key, pattern);
		lua_pop(stack, 1);
	}
	lua_pop(stack, 1);
	grown = realloc(patterns->expressions, (patterns->count ? patterns->count : 1) * sizeof(*patterns->expressions));
	if (grown)
		patterns->expressions = grown;
}

static void
applypointers(void)
{
	size_t index;
	for (index = 0; index < pointercount; index++)
		createpointer(pointers[index]);
}

/* a reload re-applies colors, border width and opacity to every client */
static void
applyclients(void)
{
	Client *client, *selected = focustop(selectedmonitor);
	Monitor *monitor;

	wl_list_for_each(client, &clients, link) {
		/* fullscreen and unmanaged clients have no border */
		if (!client_is_unmanaged(client) && !client->isfullscreen)
			client->borderwidth = borderpixels;
		drawgeom(client);
		client_set_border_color(client, client == selected ? focuscolor
				: client->isurgent ? urgentcolor : bordercolor);
		applyopacity(client, client == selected);
	}
	wl_list_for_each(monitor, &monitors, link)
		arrange(monitor);
	if (root_background)
		wlr_scene_rect_set_color(root_background, rootcolor);
}

static void
getxkb(lua_State *stack, const char *key, const char **into)
{
	if (field(stack, key)) {
		*into = keep(strdup(luaL_checkstring(stack, -1)));
		lua_pop(stack, 1);
	}
}

static void
applykeymap(void)
{
	struct xkb_context *context;
	struct xkb_keymap *keymap;

	if (!keyboard_group)
		return;
	if (!(context = xkb_context_new(XKB_CONTEXT_NO_FLAGS)))
		return;
	if ((keymap = xkb_keymap_new_from_names(context, &xkb_rules, XKB_KEYMAP_COMPILE_NO_FLAGS))) {
		wlr_keyboard_set_keymap(&keyboard_group->wlr_group->keyboard, keymap);
		xkb_keymap_unref(keymap);
	} else {
		fprintf(stderr, "oranger: bad xkb rules, keeping the old keymap\n");
	}
	xkb_context_unref(context);
	wlr_keyboard_set_repeat_info(&keyboard_group->wlr_group->keyboard,
			repeat_rate, repeat_delay);
}

static int
l_config(lua_State *stack)
{
	static const char *scrollnames[] = {"none", "two_finger", "edge", "on_button_down", NULL};
	static const int scrollvalues[] = {LIBINPUT_CONFIG_SCROLL_NO_SCROLL,
			LIBINPUT_CONFIG_SCROLL_2FG, LIBINPUT_CONFIG_SCROLL_EDGE,
			LIBINPUT_CONFIG_SCROLL_ON_BUTTON_DOWN};
	static const char *clicknames[] = {"none", "button_areas", "clickfinger", NULL};
	static const int clickvalues[] = {LIBINPUT_CONFIG_CLICK_METHOD_NONE,
			LIBINPUT_CONFIG_CLICK_METHOD_BUTTON_AREAS,
			LIBINPUT_CONFIG_CLICK_METHOD_CLICKFINGER};
	static const char *accelerationnames[] = {"flat", "adaptive", NULL};
	static const int accelerationvalues[] = {LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT,
			LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE};
	static const char *mapnames[] = {"lrm", "lmr", NULL};
	static const int mapvalues[] = {LIBINPUT_CONFIG_TAP_MAP_LRM, LIBINPUT_CONFIG_TAP_MAP_LMR};
	int count;

	luaL_checktype(stack, 1, LUA_TTABLE);

	if (field(stack, "general")) {
		count = (int)borderpixels;
		getint(stack, "border_size", &count);
		borderpixels = count < 0 ? 0 : (unsigned int)count;
		getint(stack, "gaps", &gappixels);
		if (gappixels < 0)
			gappixels = 0;
		lua_pop(stack, 1);
	}
	if (field(stack, "animation")) {
		getbool(stack, "enabled", &animation_enabled);
		getint(stack, "divisor", &animation_divisor);
		getint(stack, "snap", &animation_snap);
		if (animation_divisor < 1)
			animation_divisor = 1;
		if (animation_snap < 1)
			animation_snap = 1;
		lua_pop(stack, 1);
	}
	if (field(stack, "decoration")) {
		if (field(stack, "active_opacity")) {
			active_opacity = (float)luaL_checknumber(stack, -1);
			lua_pop(stack, 1);
		}
		if (field(stack, "inactive_opacity")) {
			inactive_opacity = (float)luaL_checknumber(stack, -1);
			lua_pop(stack, 1);
		}
		patload(stack, "opaque", &opaque);
		patload(stack, "translucent", &translucent);
		lua_pop(stack, 1);
	}
	if (field(stack, "colors")) {
		getcolor(stack, "focus", focuscolor);
		getcolor(stack, "border", bordercolor);
		getcolor(stack, "urgent", urgentcolor);
		getcolor(stack, "root", rootcolor);
		lua_pop(stack, 1);
	}
	if (field(stack, "input")) {
		getint(stack, "repeat_rate", &repeat_rate);
		getint(stack, "repeat_delay", &repeat_delay);
		getbool(stack, "follow_mouse", &sloppyfocus);
		getxkb(stack, "kb_layout", &xkb_rules.layout);
		getxkb(stack, "kb_variant", &xkb_rules.variant);
		getxkb(stack, "kb_model", &xkb_rules.model);
		getxkb(stack, "kb_options", &xkb_rules.options);
		if (field(stack, "touchpad")) {
			getbool(stack, "tap", &tap_to_click);
			getbool(stack, "tap_and_drag", &tap_and_drag);
			getbool(stack, "drag_lock", &drag_lock);
			getbool(stack, "natural_scroll", &natural_scrolling);
			getbool(stack, "dwt", &disable_while_typing);
			getbool(stack, "left_handed", &left_handed);
			getbool(stack, "middle_emulation", &middle_button_emulation);
			getenum(stack, "scroll_method", scrollnames, scrollvalues, &scroll_method);
			getenum(stack, "click_method", clicknames, clickvalues, &click_method);
			getenum(stack, "accel_profile", accelerationnames, accelerationvalues, &acceleration_profile);
			getenum(stack, "tap_button_map", mapnames, mapvalues, &button_map);
			if (field(stack, "accel_speed")) {
				acceleration_speed = luaL_checknumber(stack, -1);
				lua_pop(stack, 1);
			}
			lua_pop(stack, 1);
		}
		lua_pop(stack, 1);
	}
	return 0;
}

static int
l_bind(lua_State *stack)
{
	const char *specification = luaL_checkstring(stack, 1);
	Dispatch *dispatch;
	uint32_t modifiers;
	xkb_keysym_t symbol;
	int at, reference;

	/* the description at 2 may be left out, so the dispatcher or function
	 * is at 2 or 3 */
	at = (lua_isfunction(stack, 2) || luaL_testudata(stack, 2, DISPATCH_MT)) ? 2 : 3;

	if (!parsekey(specification, &modifiers, &symbol))
		return luaL_error(stack, "cannot parse key '%s'", specification);

	if (lua_isfunction(stack, at)) {
		lua_pushvalue(stack, at);
		reference = luaL_ref(stack, LUA_REGISTRYINDEX);
		bindremove(modifiers, symbol);
		bindadd(modifiers, symbol, NULL, (Arg){.integer = reference});
		return 0;
	}
	dispatch = luaL_checkudata(stack, at, DISPATCH_MT);
	bindremove(modifiers, symbol);
	bindadd(modifiers, symbol, dispatch->action->name, dispatch->argument);
	return 0;
}

static int
l_unbind(lua_State *stack)
{
	const char *specification = luaL_checkstring(stack, 1);
	uint32_t modifiers;
	xkb_keysym_t symbol;

	if (!parsekey(specification, &modifiers, &symbol))
		return luaL_error(stack, "cannot parse key '%s'", specification);
	bindremove(modifiers, symbol);
	return 0;
}

/* anything added to package.loaded after this was require()d by the config */
static void
basemodssnap(void)
{
	int snap, loaded;

	lua_newtable(lua);
	snap = lua_gettop(lua);
	lua_getglobal(lua, "package");
	lua_getfield(lua, -1, "loaded");
	loaded = lua_gettop(lua);

	lua_pushnil(lua);
	while (lua_next(lua, loaded)) {
		lua_pop(lua, 1);            /* the module; its name stays for lua_next */
		lua_pushvalue(lua, -1);
		lua_pushboolean(lua, 1);
		lua_rawset(lua, snap);
	}
	lua_settop(lua, snap);
	basemodules = luaL_ref(lua, LUA_REGISTRYINDEX);
}

/* the Lua state outlives a reload, so a require()d file such as a theme
 * would otherwise never be read again */
static void
usermodsclear(void)
{
	int base, loaded;

	if (!lua || basemodules == LUA_NOREF)
		return;

	lua_rawgeti(lua, LUA_REGISTRYINDEX, basemodules);
	base = lua_gettop(lua);
	lua_getglobal(lua, "package");
	lua_getfield(lua, -1, "loaded");
	loaded = lua_gettop(lua);

	lua_pushnil(lua);
	while (lua_next(lua, loaded)) {
		lua_pop(lua, 1);
		lua_pushvalue(lua, -1);
		lua_rawget(lua, base);
		if (lua_isnil(lua, -1)) {
			lua_pop(lua, 1);
			lua_pushvalue(lua, -1);
			lua_pushnil(lua);
			lua_rawset(lua, loaded);
		} else {
			lua_pop(lua, 1);
		}
	}
	lua_settop(lua, base - 1);
}

/* $XDG_CONFIG_HOME, or ~/.config; a relative value counts as unset */
static const char *
confighome(void)
{
	static char directory[512];
	const char *xdg = getenv("XDG_CONFIG_HOME"), *home = getenv("HOME");

	if (xdg && *xdg == '/')
		return xdg;
	snprintf(directory, sizeof(directory), "%s/.config", home ? home : "/root");
	return directory;
}

static void
scriptopen(void)
{
	const Action *action;
	char path[512];

	lua = luaL_newstate();
	luaL_openlibs(lua);
	basemodssnap();
	luaL_newmetatable(lua, DISPATCH_MT);
	lua_pushcfunction(lua, l_dispatch_call);
	lua_setfield(lua, -2, "__call");
	lua_pop(lua, 1);

	luaL_newmetatable(lua, MONITOR_MT);
	lua_pushcfunction(lua, l_monitor_index);    lua_setfield(lua, -2, "__index");
	lua_pushcfunction(lua, l_monitor_newindex); lua_setfield(lua, -2, "__newindex");
	lua_pushcfunction(lua, l_monitor_tostring); lua_setfield(lua, -2, "__tostring");
	lua_pushcfunction(lua, l_handle_eq);        lua_setfield(lua, -2, "__eq");
	lua_pop(lua, 1);

	luaL_newmetatable(lua, CLIENT_MT);
	lua_pushcfunction(lua, l_client_index);    lua_setfield(lua, -2, "__index");
	lua_pushcfunction(lua, l_client_newindex); lua_setfield(lua, -2, "__newindex");
	lua_pushcfunction(lua, l_client_tostring); lua_setfield(lua, -2, "__tostring");
	lua_pushcfunction(lua, l_handle_eq);       lua_setfield(lua, -2, "__eq");
	lua_pop(lua, 1);

	/* the user's directory, then the shipped one */
	snprintf(path, sizeof(path), "%s/oranger/?.lua;" SYSCONF "/?.lua",
			confighome());
	lua_getglobal(lua, "package");
	lua_pushstring(lua, path);
	lua_setfield(lua, -2, "path");
	lua_pop(lua, 1);

	lua_newtable(lua);                            /* oranger */
	lua_pushcfunction(lua, l_bind);
	lua_setfield(lua, -2, "bind");
	lua_pushcfunction(lua, l_unbind);
	lua_setfield(lua, -2, "unbind");
	lua_pushcfunction(lua, l_config);
	lua_setfield(lua, -2, "config");
	lua_pushcfunction(lua, l_focused);
	lua_setfield(lua, -2, "focused");
	lua_pushcfunction(lua, l_clients);
	lua_setfield(lua, -2, "clients");
	lua_pushcfunction(lua, l_monitor);
	lua_setfield(lua, -2, "monitor");
	lua_pushcfunction(lua, l_monitors);
	lua_setfield(lua, -2, "monitors");
	lua_pushcfunction(lua, l_layouts);
	lua_setfield(lua, -2, "layouts");
	lua_pushcfunction(lua, l_layout);
	lua_setfield(lua, -2, "layout");
	lua_pushcfunction(lua, l_arrange);
	lua_setfield(lua, -2, "arrange");
	lua_pushcfunction(lua, l_window_rule);
	lua_setfield(lua, -2, "window_rule");
	lua_pushcfunction(lua, l_monitor_rule);
	lua_setfield(lua, -2, "monitor_rule");
	lua_pushcfunction(lua, l_env);
	lua_setfield(lua, -2, "env");

	lua_newtable(lua);                            /* oranger.dsp */
	for (action = actions; action < actions + actioncount; action++) {
		lua_pushlightuserdata(lua, (void *)action);
		lua_pushcclosure(lua, l_dispatch, 1);
		lua_setfield(lua, -2, action->name);
	}
	lua_setfield(lua, -2, "dsp");
	lua_setglobal(lua, "oranger");
}

/* loads into a fresh bind set and swaps it in only if the whole file ran */
/* (hole oranger-forms-config :tags oranger :needs oranger-plain-dwl) the config is Lua; binds, trays, tray toggle scope and scheme path should be forms (decisions 11, 12). */
static void
scriptload(void)
{
	const char *configfile = getenv("ORANGER_CONFIG");
	char path[512];
	Key *oldkeys = luakeys;
	size_t oldcount = luakeycount, oldownedcount = ownedcount;
	void **oldowned = owned;

	if (!configfile) {
		snprintf(path, sizeof(path), "%s/oranger/oranger.lua", confighome());
		configfile = path;
	}
	if (access(configfile, R_OK) != 0) {
		if (access(SYSCONFIG, R_OK) != 0) {
			fprintf(stderr, "oranger: no config at %s or %s, using defaults\n",
					configfile, SYSCONFIG);
			return;
		}
		fprintf(stderr, "oranger: no config at %s\n", configfile);
		configfile = SYSCONFIG;
	}

	luakeys = NULL;
	luakeycount = 0;
	owned = NULL;
	ownedcount = 0;

	usermodsclear();

	if (luaL_dofile(lua, configfile) != LUA_OK) {
		fprintf(stderr, "oranger: %s\n", lua_tostring(lua, -1));
		lua_pop(lua, 1);
		bindclear();     /* whatever this attempt managed to build */
		wrulesclear();
		mrulesclear();
		luakeys = oldkeys;
		luakeycount = oldcount;
		owned = oldowned;
		ownedcount = oldownedcount;
		fprintf(stderr, "oranger: config not loaded, keeping %s\n",
				oldcount ? "the previous binds" : "defaults");
		return;
	}

	while (oldcount)
		if (!oldkeys[--oldcount].action)
			luadrop(oldkeys[oldcount].argument.integer);
	while (oldownedcount)
		free(oldowned[--oldownedcount]);
	free(oldowned);
	free(oldkeys);
	fprintf(stderr, "oranger: %s, %zu binds\n", configfile, luakeycount);
	/* push the new settings onto what is already live */
	applyclients();
	applypointers();
	applykeymap();
}

void
reload(const Arg *argument)
{
	scriptload();
}

void
scriptsetup(void)
{
	scriptopen();
	scriptload();
}

void
scriptcleanup(void)
{
	wrulesclear();
	mrulesclear();
	patclear(&opaque);
	patclear(&translucent);
	if (lua)
		lua_close(lua);
	lua = NULL;
	basemodules = LUA_NOREF;
	bindclear();
}
