/* See LICENSE file for copyright and license details. */
#include "oranger.h"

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
	/* Focus the next or previous client (in tiling order) on selmon */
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
	/* If only one client is visible on selmon, then c == sel */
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

void
monocle(Monitor *monitor)
{
	Client *client;
	int count = 0;

	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		resize(client, monitor->windowarea, 0);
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
	if (!selectedmonitor)
		return;
	if (!argument || !argument->pointer || argument->pointer != selectedmonitor->layout[selectedmonitor->selectedlayout])
		selectedmonitor->selectedlayout ^= 1;
	if (argument && argument->pointer)
		selectedmonitor->layout[selectedmonitor->selectedlayout] = (Layout *)argument->pointer;
	strncpy(selectedmonitor->layoutsymbol, selectedmonitor->layout[selectedmonitor->selectedlayout]->symbol, LENGTH(selectedmonitor->layoutsymbol));
	arrange(selectedmonitor);
	printstatus();
}

/* arg > 1.0 will set mfact absolutely */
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

/* (hole oranger-tabs :tags oranger) windows tile; a window with no parent should fill the area as a tab, and only the selected tab is drawn (decision 9). */
void
tile(Monitor *monitor)
{
	unsigned int masterwidth, masteroffset, stackoffset;
	int index, count = 0;
	Client *client;

	wl_list_for_each(client, &clients, link)
		if (VISIBLEON(client, monitor) && !client->isfloating && !client->isfullscreen)
			count++;
	if (count == 0)
		return;

	if (count > monitor->mastercount)
		masterwidth = monitor->mastercount ? (int)roundf(monitor->windowarea.width * monitor->masterfactor) : 0;
	else
		masterwidth = monitor->windowarea.width;
	index = masteroffset = stackoffset = 0;
	wl_list_for_each(client, &clients, link) {
		if (!VISIBLEON(client, monitor) || client->isfloating || client->isfullscreen)
			continue;
		if (index < monitor->mastercount) {
			resize(client, (struct wlr_box){.x = monitor->windowarea.x, .y = monitor->windowarea.y + masteroffset, .width = masterwidth,
				.height = (monitor->windowarea.height - masteroffset) / (MIN(count, monitor->mastercount) - index)}, 0);
			masteroffset += client->geometry.height;
		} else {
			resize(client, (struct wlr_box){.x = monitor->windowarea.x + masterwidth, .y = monitor->windowarea.y + stackoffset,
				.width = monitor->windowarea.width - masterwidth, .height = (monitor->windowarea.height - stackoffset) / (count - index)}, 0);
			stackoffset += client->geometry.height;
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

	/* Search for the first tiled window that is not sel, marking sel as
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

	/* If we passed sel, move c to the front; otherwise, move sel to the
	 * front */
	if (!selected)
		selected = client;
	wl_list_remove(&selected->link);
	wl_list_insert(&clients, &selected->link);

	focusclient(selected, 1);
	arrange(selectedmonitor);
}
