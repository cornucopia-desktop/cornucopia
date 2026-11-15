/* See LICENSE file for copyright and license details. */
#include <lauxlib.h>

#include "oranger.h"
#include "client.h"

#define LUASTEPS 2000000 /* generous for geometry, fatal for a loop */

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

void
focusstack(const Arg *argument)
{
	/* Focus the next or previous client (in tiling order) on selectedmonitor */
	Client *client, *selected = focustop(selectedmonitor);
	if (!selected || (selected->isfullscreen && !client_has_children(selected)))
		return;
	if (argument->integer > 0) {
		wl_list_for_each(client, &selected->link, link) {
			if (&client->link == &clients)
				continue; /* wrap past the sentinel node */
			if (VISIBLEON(client, selectedmonitor))
				break; /* found it */
		}
	} else {
		wl_list_for_each_reverse(client, &selected->link, link) {
			if (&client->link == &clients)
				continue; /* wrap past the sentinel node */
			if (VISIBLEON(client, selectedmonitor))
				break; /* found it */
		}
	}
	/* If only one client is visible on selectedmonitor, then client == selected */
	focusclient(client, 1);
}

void
incnmaster(const Arg *argument)
{
	if (!argument || !selectedmonitor)
		return;
	selectedmonitor->mastercount = MAX(selectedmonitor->mastercount + argument->integer, 0);
	arrange(selectedmonitor);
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
void
setmfact(const Arg *argument)
{
	float factor;

	if (!argument || !selectedmonitor || !selectedmonitor->layout[selectedmonitor->selectedlayout]->arrange)
		return;
	factor = argument->fraction < 1.0f ? argument->fraction + selectedmonitor->masterfactor : argument->fraction - 1.0f;
	if (factor < 0.1 || factor > 0.9)
		return;
	selectedmonitor->masterfactor = factor;
	arrange(selectedmonitor);
}

/* (hole layout-order :tags (oranger) :sev gap) counts dwl's client list; a Lua layout's order is not kept yet */
int
layout_position(Client *client)
{
	Client *other;
	int position = 1;

	wl_list_for_each(other, &clients, link) {
		if (other == client)
			return position;
		if (other->monitor == client->monitor && other->tags & client->tags)
			position++;
	}
	return 0;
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

void
togglefullscreen(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (selected)
		setfullscreen(selected, !selected->isfullscreen);
}

void
zoom(const Arg *argument)
{
	Client *client, *selected = focustop(selectedmonitor);

	if (!selected || !selectedmonitor || !selectedmonitor->layout[selectedmonitor->selectedlayout]->arrange || selected->isfloating)
		return;

	/* Search for the first tiled window that is not selected, marking selected as
	 * NULL if we pass it along the way */
	wl_list_for_each(client, &clients, link) {
		if (VISIBLEON(client, selectedmonitor) && !client->isfloating) {
			if (client != selected)
				break;
			selected = NULL;
		}
	}

	/* Return if no other tiled window was found */
	if (&client->link == &clients)
		return;

	/* If we passed selected, move client to the front; otherwise, move selected to the
	 * front */
	if (!selected)
		selected = client;
	wl_list_remove(&selected->link);
	wl_list_insert(&clients, &selected->link);

	focusclient(selected, 1);
	arrange(selectedmonitor);
}

/* stops a layout that never returns; that layout falls back to tile */
static void
luawatchdog(lua_State *stack, lua_Debug *debug)
{
	lua_sethook(stack, NULL, 0, 0);
	luaL_error(stack, "layout ran for %d steps without finishing", LUASTEPS);
}

void
luaarrange(Monitor *monitor)
{
	const Layout *layout = monitor->layout[monitor->selectedlayout];
	Client *client;
	int index = (int)(layout - lualayouts), count = 0;

	if (index < 0 || index >= lualayoutcount || !lua)
		return;
	if (lualayoutreferences[index] == LUA_NOREF) {
		tile(monitor);   /* the config went away under us */
		return;
	}

	lua_rawgeti(lua, LUA_REGISTRYINDEX, lualayoutreferences[index]);
	lua_newtable(lua);                                  /* ctx */
	pushmonitor(lua, monitor);                         lua_setfield(lua, -2, "monitor");
	pushclient(lua, focustop(monitor));                lua_setfield(lua, -2, "focused");
	lua_pushinteger(lua, monitor->windowarea.x);       lua_setfield(lua, -2, "x");
	lua_pushinteger(lua, monitor->windowarea.y);       lua_setfield(lua, -2, "y");
	lua_pushinteger(lua, monitor->windowarea.width);   lua_setfield(lua, -2, "width");
	lua_pushinteger(lua, monitor->windowarea.height);  lua_setfield(lua, -2, "height");
	lua_pushinteger(lua, monitor->mastercount);        lua_setfield(lua, -2, "nmaster");
	lua_pushnumber(lua, monitor->masterfactor);        lua_setfield(lua, -2, "mfact");

	/* Exactly what tile() iterates: visible, tiled, not fullscreen. */
	lua_newtable(lua);
	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		pushclient(lua, client);
		lua_rawseti(lua, -2, ++count);
	}
	lua_setfield(lua, -2, "clients");

	lua_sethook(lua, luawatchdog, LUA_MASKCOUNT, LUASTEPS);
	inlayout = 1;
	if (lua_pcall(lua, 1, 0, 0) != LUA_OK) {
		inlayout = 0;
		lua_sethook(lua, NULL, 0, 0);
		fprintf(stderr, "oranger: layout '%s': %s\n", lualayoutnames[index],
				lua_tostring(lua, -1));
		lua_pop(lua, 1);
		/* stop calling it, or it fills the log every frame */
		luadrop(lualayoutreferences[index]);
		lualayoutreferences[index] = LUA_NOREF;
		tile(monitor);
		return;
	}
	inlayout = 0;
	lua_sethook(lua, NULL, 0, 0);
}
