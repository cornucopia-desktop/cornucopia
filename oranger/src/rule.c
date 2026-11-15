/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "client.h"

WindowRule *luawindowrules;
size_t luawindowrulecount;
MonRule *luamonitorrules;
size_t luamonitorrulecount;

static void wrulesapply(Client *client);

void
applyrules(Client *client)
{
	/* rule matching */
	const char *appid, *title;
	uint32_t newtags = 0;
	int index;
	const Rule *rule;
	Monitor *target = selectedmonitor, *monitor;

	appid = client_get_appid(client);
	title = client_get_title(client);

	for (rule = rules; rule < rules + rulecount; rule++) {
		if ((!rule->title || strstr(title, rule->title))
				&& (!rule->id || strstr(appid, rule->id))) {
			client->isfloating = rule->isfloating;
			newtags |= rule->tags;
			index = 0;
			wl_list_for_each(monitor, &monitors, link) {
				if (rule->monitor == index++)
					target = monitor;
			}
		}
	}

	client->isfloating |= client_is_float_type(client);
	/* so setlayout can tell this float from one the user made */
	client->rulefloat = client->isfloating;
	setmon(client, target, newtags);
	wrulesapply(client); /* last, because setmon overwrites borderwidth and tags */
}

void
mrulesclear(void)
{
	while (luamonitorrulecount)
		luadrop(luamonitorrules[--luamonitorrulecount].reference);
	free(luamonitorrules);
	luamonitorrules = NULL;
}

/* returns the scale to set, or 0 to leave it */
float
mrulesapply(Monitor *monitor, const char *name)
{
	float scale = 0;
	size_t index;

	for (index = 0; index < luamonitorrulecount; index++) {
		if (luamonitorrules[index].name[0] && !strstr(name, luamonitorrules[index].name))
			continue;
		lua_rawgeti(lua, LUA_REGISTRYINDEX, luamonitorrules[index].reference);
		if (field(lua, "mfact"))   { monitor->masterfactor = (float)lua_tonumber(lua, -1); lua_pop(lua, 1); }
		if (field(lua, "nmaster")) { monitor->mastercount = (int)lua_tointeger(lua, -1); lua_pop(lua, 1); }
		if (field(lua, "x"))       { monitor->geometry.x = (int)lua_tointeger(lua, -1); lua_pop(lua, 1); }
		if (field(lua, "y"))       { monitor->geometry.y = (int)lua_tointeger(lua, -1); lua_pop(lua, 1); }
		if (field(lua, "scale"))   { scale = (float)lua_tonumber(lua, -1); lua_pop(lua, 1); }
		if (field(lua, "layout")) {
			const char *want = lua_tostring(lua, -1);
			const Layout *layout;
			int entry;
			for (layout = layouts; layout < layouts + layoutcount; layout++)
				if (!strcmp(layout->name, want))
					monitor->layout[0] = layout;
			for (entry = 0; entry < lualayoutcount; entry++)
				if (!strcmp(lualayoutnames[entry], want))
					monitor->layout[0] = &lualayouts[entry];
			lua_pop(lua, 1);
		}
		lua_pop(lua, 1);
	}
	return scale;
}

void
wrulesclear(void)
{
	while (luawindowrulecount) {
		luawindowrulecount--;
		if (luawindowrules[luawindowrulecount].hasid)
			regfree(&luawindowrules[luawindowrulecount].id);
		if (luawindowrules[luawindowrulecount].hastitle)
			regfree(&luawindowrules[luawindowrulecount].title);
		luadrop(luawindowrules[luawindowrulecount].reference);
	}
	free(luawindowrules);
	luawindowrules = NULL;
}

static void
wrulesapply(Client *client)
{
	const char *appid = client_get_appid(client), *title = client_get_title(client);
	size_t index;
	int value, moved = 0;

	for (index = 0; index < luawindowrulecount; index++) {
		WindowRule *rule = &luawindowrules[index];
		if (rule->hasid && (!appid || regexec(&rule->id, appid, 0, NULL, 0)))
			continue;
		if (rule->hastitle && (!title || regexec(&rule->title, title, 0, NULL, 0)))
			continue;

		lua_rawgeti(lua, LUA_REGISTRYINDEX, rule->reference);
		if (field(lua, "tags")) {
			value = (int)lua_tointeger(lua, -1);
			client->tags = value <= 0 ? client->tags : (uint32_t)1 << (value - 1);
			moved = 1;
			lua_pop(lua, 1);
		}
		/* "tile = true" and "floating = false" mean the same */
		if (field(lua, "floating")) {
			setfloating(client, lua_toboolean(lua, -1));
			lua_pop(lua, 1);
		}
		if (field(lua, "tile")) {
			setfloating(client, !lua_toboolean(lua, -1));
			lua_pop(lua, 1);
		}
		if (field(lua, "borderpx")) {
			client->borderwidth = (unsigned int)lua_tointeger(lua, -1);
			moved = 1;
			lua_pop(lua, 1);
		}
		if (field(lua, "bordercolor")) {
			float color[4];
			tocolor(lua, -1, color);
			client_set_border_color(client, color);
			lua_pop(lua, 1);
		}
		lua_pop(lua, 1);
	}
	if (moved && client->monitor) {
		client->rulefloat = client->isfloating;
		arrange(client->monitor);
		wire_publish();
	}
}
