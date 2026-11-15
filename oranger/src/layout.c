/* See LICENSE file for copyright and license details. */
#include <lauxlib.h>

#include "oranger.h"
#include "client.h"


/* fixed, because a monitor holds a const Layout * into it */
Layout lualayouts[MAXLUALAYOUTS];
char lualayoutnames[MAXLUALAYOUTS][32];
int lualayoutreferences[MAXLUALAYOUTS];
int lualayoutcount;
int inlayout;

void
arrange(Monitor *monitor)
{
	Client *client;

	if (!monitor->wlr_output->enabled)
		return;

	wl_list_for_each(client, &clients, link) {
		if (client->monitor == monitor) {
			wlr_scene_node_set_enabled(&client->scene->node, VISIBLEON(client, monitor));
			client_set_suspended(client, !VISIBLEON(client, monitor));
		}
	}

	wlr_scene_node_set_enabled(&monitor->fullscreen_background->node,
			(client = focustop(monitor)) && client->isfullscreen);

	strncpy(monitor->layoutsymbol, monitor->layout[monitor->selectedlayout]->symbol, LENGTH(monitor->layoutsymbol));

	/* We move all clients (except fullscreen and unmanaged) to LyrTile while
	 * in floating layout to avoid "real" floating clients be always on top */
	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor || client->scene->node.parent == layers[LyrFS])
			continue;

		wlr_scene_node_reparent(&client->scene->node,
				(!monitor->layout[monitor->selectedlayout]->arrange && client->isfloating)
						? layers[LyrTile]
						: (monitor->layout[monitor->selectedlayout]->arrange && client->isfloating)
								? layers[LyrFloat]
								: client->scene->node.parent);
	}

	if (monitor->layout[monitor->selectedlayout]->arrange)
		monitor->layout[monitor->selectedlayout]->arrange(monitor);
	motionnotify(0, NULL, 0, 0, 0, 0);
	checkidleinhibitor(NULL);
}



/* half a gap off each side; applied to the area and again to each window,
 * so window-to-window and window-to-edge both come to gappixels */
static struct wlr_box
gapped(struct wlr_box box)
{
	int half = gappixels / 2;

	box.x += half;
	box.y += half;
	box.width = MAX(1, box.width - gappixels);
	box.height = MAX(1, box.height - gappixels);
	return box;
}

void
monocle(Monitor *monitor)
{
	Client *client;
	int count = 0;

	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		resize(client, gapped(gapped(monitor->windowarea)), 0);
		count++;
	}
	if (count)
		snprintf(monitor->layoutsymbol, LENGTH(monitor->layoutsymbol), "[%d]", count);
	if ((client = focustop(monitor)))
		wlr_scene_node_raise_to_top(&client->scene->node);
}

void
setlayout(const Arg *argument)
{
	Client *client;

	if (!selectedmonitor)
		return;
	if (!argument || !argument->pointer || argument->pointer != selectedmonitor->layout[selectedmonitor->selectedlayout])
		selectedmonitor->selectedlayout ^= 1;
	if (argument && argument->pointer)
		selectedmonitor->layout[selectedmonitor->selectedlayout] = (Layout *)argument->pointer;
	strncpy(selectedmonitor->layoutsymbol, selectedmonitor->layout[selectedmonitor->selectedlayout]->symbol, LENGTH(selectedmonitor->layoutsymbol));
	/* a tiling layout re-tiles what the user floated, not what a rule did */
	if (selectedmonitor->layout[selectedmonitor->selectedlayout]->arrange) {
		wl_list_for_each(client, &clients, link)
			if (client->monitor == selectedmonitor && client->isfloating && !client->rulefloat)
				setfloating(client, 0);
	}
	arrange(selectedmonitor);
	wire_publish();
}

/* argument > 1.0 will set masterfactor absolutely */

int
workspace_number(uint32_t tags)
{
	return tags ? __builtin_ctz(tags) + 1 : 0;
}

/* the # order is the client list's; a Lua layout reorders it to the order it returns */
static int
inorder(Client *client, Monitor *monitor, int workspace)
{
	return client->monitor == monitor && client->tags & 1u << (workspace - 1);
}

int
layout_count(Monitor *monitor, int workspace)
{
	Client *client;
	int count = 0;

	wl_list_for_each(client, &clients, link)
		count += inorder(client, monitor, workspace);
	return count;
}

int
layout_position(Client *client)
{
	Client *other;
	int workspace = workspace_number(client->tags), position = 0;

	wl_list_for_each(other, &clients, link) {
		position += inorder(other, client->monitor, workspace);
		if (other == client)
			return position;
	}
	return 0;
}

/* NULL past the end */
Client *
layout_window(Monitor *monitor, int workspace, int position)
{
	Client *client;

	wl_list_for_each(client, &clients, link)
		if (inorder(client, monitor, workspace) && --position == 0)
			return client;
	return NULL;
}

void
tile(Monitor *monitor)
{
	unsigned int masterwidth, masteroffset, stackoffset;
	int index, count = 0;
	Client *client;
	/* running totals use the ungapped box, not client->geometry */
	struct wlr_box windowarea = gapped(monitor->windowarea);

	wl_list_for_each(client, &clients, link)
		if (VISIBLEON(client, monitor) && !client->isfloating && !client->isfullscreen)
			count++;
	if (count == 0)
		return;

	if (count > monitor->mastercount)
		masterwidth = monitor->mastercount ? (int)roundf(windowarea.width * monitor->masterfactor) : 0;
	else
		masterwidth = windowarea.width;
	index = masteroffset = stackoffset = 0;
	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		if (index < monitor->mastercount) {
			struct wlr_box box = {.x = windowarea.x, .y = windowarea.y + masteroffset, .width = masterwidth,
				.height = (windowarea.height - masteroffset) / (MIN(count, monitor->mastercount) - index)};
			resize(client, gapped(box), 0);
			masteroffset += box.height;
		} else {
			struct wlr_box box = {.x = windowarea.x + masterwidth, .y = windowarea.y + stackoffset,
				.width = windowarea.width - masterwidth, .height = (windowarea.height - stackoffset) / (count - index)};
			resize(client, gapped(box), 0);
			stackoffset += box.height;
		}
		index++;
	}
}

void
togglefloating(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	/* return if fullscreen */
	if (selected && !selected->isfullscreen)
		setfloating(selected, !selected->isfloating);
}



/* stops a layout that never returns; that layout falls back to tile */

typedef struct {
	Client *client;
	struct wlr_box box;
	int hide;
} Placement;

static int
integer_field(const char *key, int *value)
{
	int isinteger;

	lua_getfield(lua, -1, key);
	*value = (int)lua_tointegerx(lua, -1, &isinteger);
	lua_pop(lua, 1);
	return isinteger;
}

/* Checks the layout's answer: every window once, each with a rectangle inside the monitor or hide. */
static const char *
placements_read(Monitor *monitor, Client **windows, int count, Placement *placements)
{
	struct wlr_box area = monitor->geometry;
	int entry, index, identifier;

	if (!lua_istable(lua, -1) || (int)lua_rawlen(lua, -1) != count)
		return "must return a list holding every window once";
	for (entry = 0; entry < count; entry++) {
		Placement *placement = &placements[entry];

		lua_rawgeti(lua, -1, entry + 1);
		if (!lua_istable(lua, -1) || !integer_field("id", &identifier)) {
			lua_pop(lua, 1);
			return "an entry has no id";
		}
		for (index = 0; index < count && !(windows[index]
				&& windows[index]->identifier == (unsigned int)identifier); index++);
		if (index == count) {
			lua_pop(lua, 1);
			return "an id is not one of ctx.windows, or comes twice";
		}
		placement->client = windows[index];
		windows[index] = NULL;
		lua_getfield(lua, -1, "hide");
		placement->hide = lua_toboolean(lua, -1);
		lua_pop(lua, 1);
		if (!placement->hide && (!integer_field("x", &placement->box.x)
				|| !integer_field("y", &placement->box.y)
				|| !integer_field("width", &placement->box.width)
				|| !integer_field("height", &placement->box.height)
				|| placement->box.width < 1 || placement->box.height < 1
				|| placement->box.x < area.x || placement->box.y < area.y
				|| placement->box.x + placement->box.width > area.x + area.width
				|| placement->box.y + placement->box.height > area.y + area.height)) {
			lua_pop(lua, 1);
			return "a rectangle is missing or leaves the monitor";
		}
		lua_pop(lua, 1);
	}
	return NULL;
}

/* The returned order becomes the # order: the windows take their places in the client list. */
static void
placements_apply(struct wl_list *anchor, Placement *placements, int count)
{
	int entry;

	for (entry = 0; entry < count; entry++)
		wl_list_remove(&placements[entry].client->link);
	for (entry = 0; entry < count; entry++) {
		Client *client = placements[entry].client;
		wl_list_insert(anchor, &client->link);
		anchor = &client->link;
		if (placements[entry].hide) {
			wlr_scene_node_set_enabled(&client->scene->node, 0);
			client_set_suspended(client, 1);
		} else {
			resize(client, placements[entry].box, 0);
		}
	}
}

void
luaarrange(Monitor *monitor)
{
	const Layout *layout = monitor->layout[monitor->selectedlayout];
	Client *client, *focused = focustop(monitor), **windows;
	Placement *placements;
	struct wl_list *anchor = NULL;
	const char *error = NULL;
	int index = (int)(layout - lualayouts), count = 0;

	if (index < 0 || index >= lualayoutcount || !lua)
		return;
	if (lualayoutreferences[index] == LUA_NOREF) {
		tile(monitor);   /* the config went away under us */
		return;
	}
	/* what tile() places: visible, tiled, not fullscreen */
	wl_list_for_each(client, &clients, link)
		count += VISIBLEON(client, monitor) && !client->isfloating && !client->isfullscreen;
	if (!count)
		return;
	windows = ecalloc(count, sizeof *windows);
	placements = ecalloc(count, sizeof *placements);

	lua_rawgeti(lua, LUA_REGISTRYINDEX, lualayoutreferences[index]);
	lua_newtable(lua);                                    /* ctx */
	lua_createtable(lua, 0, 4);
	lua_pushinteger(lua, monitor->windowarea.x);         lua_setfield(lua, -2, "x");
	lua_pushinteger(lua, monitor->windowarea.y);         lua_setfield(lua, -2, "y");
	lua_pushinteger(lua, monitor->windowarea.width);     lua_setfield(lua, -2, "width");
	lua_pushinteger(lua, monitor->windowarea.height);    lua_setfield(lua, -2, "height");
	lua_setfield(lua, -2, "area");
	lua_pushstring(lua, monitor->wlr_output->name);      lua_setfield(lua, -2, "monitor");
	lua_pushinteger(lua, monitor->mastercount);          lua_setfield(lua, -2, "nmaster");
	lua_pushnumber(lua, monitor->masterfactor);          lua_setfield(lua, -2, "mfact");
	lua_pushinteger(lua, gappixels);                     lua_setfield(lua, -2, "gaps");
	lua_createtable(lua, count, 0);
	count = 0;
	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		if (!anchor)
			anchor = client->link.prev;
		windows[count] = client;
		lua_createtable(lua, 0, 3);
		lua_pushinteger(lua, client->identifier);       lua_setfield(lua, -2, "id");
		lua_pushstring(lua, client_get_appid(client));  lua_setfield(lua, -2, "app");
		lua_pushboolean(lua, client->isurgent);         lua_setfield(lua, -2, "urgent");
		lua_rawseti(lua, -2, ++count);
		if (client == focused) {
			lua_pushinteger(lua, client->identifier);
			lua_setfield(lua, -3, "focused");
		}
	}
	lua_setfield(lua, -2, "windows");

	inlayout = 1;
	if (luarun(1, 1) != LUA_OK)
		error = lua_tostring(lua, -1);
	else
		error = placements_read(monitor, windows, count, placements);
	inlayout = 0;
	if (error) {
		fprintf(stderr, "oranger: layout '%s': %s; tile until a reload\n", lualayoutnames[index], error);
		/* stop calling it, or it fills the log every frame */
		luadrop(lualayoutreferences[index]);
		lualayoutreferences[index] = LUA_NOREF;
		tile(monitor);
	} else {
		placements_apply(anchor, placements, count);
	}
	lua_pop(lua, 1);
	free(windows);
	free(placements);
}
