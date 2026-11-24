/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static int istab(Client *client, Monitor *monitor);
static unsigned int layerof(Client *client);
static void selecttab(Client *tab);
static Client *tabat(Monitor *monitor, int place);

/* Tabs fill the area. Only the tab of the focused window draws, with its children. */
void
arrange(Monitor *monitor)
{
	Client *client, *shown;
	int drawn;

	if (!monitor->wlr_output->enabled)
		return;

	shown = (client = focustop(monitor)) ? rootof(client) : NULL;
	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor)
			continue;
		drawn = VISIBLEON(client, monitor) && rootof(client) == shown;
		wlr_scene_node_reparent(&client->scene->node, layers[layerof(client)]);
		wlr_scene_node_set_enabled(&client->scene->node, drawn);
		client_set_suspended(client, !drawn);
		if (istab(client, monitor) && !client->isfullscreen)
			resize(client, monitor->windowarea);
	}

	wlr_scene_node_set_enabled(&monitor->fullscreen_background->node,
			(client = focustop(monitor)) && client->isfullscreen);

	motionnotify(0, NULL, 0, 0, 0, 0);
	checkidleinhibitor(NULL);
}

/* the next or previous tab on the focused monitor, wrapping */
void
focustab(const Arg *argument)
{
	Client *client, *selected = focustop(selectedmonitor);
	if (!selected)
		return;
	selected = rootof(selected);
	if (argument->integer > 0) {
		wl_list_for_each(client, &selected->link, link) {
			if (&client->link == &clients)
				continue; /* wrap past the sentinel node */
			if (istab(client, selectedmonitor))
				break;
		}
	} else {
		wl_list_for_each_reverse(client, &selected->link, link) {
			if (&client->link == &clients)
				continue; /* wrap past the sentinel node */
			if (istab(client, selectedmonitor))
				break;
		}
	}
	selecttab(client);
}

int
istab(Client *client, Monitor *monitor)
{
	return VISIBLEON(client, monitor) && !client_get_parent(client);
}

unsigned int
layerof(Client *client)
{
	if (client->isfullscreen || rootof(client)->isfullscreen)
		return LyrFS;
	return client_get_parent(client) ? LyrFloat : LyrTile;
}

/* the focused tab moves to place N, counted from 1 */
void
movetab(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor), *target;
	int place = argument->integer;

	if (!selected || !(target = tabat(selectedmonitor, place)) || target == rootof(selected))
		return;
	selected = rootof(selected);
	wl_list_remove(&selected->link);
	if ((target = tabat(selectedmonitor, place)))
		wl_list_insert(target->link.prev, &selected->link);
	else
		wl_list_insert(&tabat(selectedmonitor, place - 1)->link, &selected->link);
	printstatus();
}

/* the focused tab moves one place right (+1) or left (-1), stopping at the ends */
void
shifttab(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor), *client;
	int place = 0;

	if (!selected)
		return;
	selected = rootof(selected);
	wl_list_for_each(client, &clients, link) {
		if (istab(client, selectedmonitor))
			place++;
		if (client == selected)
			break;
	}
	if (place + argument->integer >= 1)
		movetab(&(Arg){.integer = place + argument->integer});
}

/* the tab's window focused last, the tab itself or one of its children */
void
selecttab(Client *tab)
{
	Client *client;
	wl_list_for_each(client, &focusorder, focuslink) {
		if (rootof(client) == tab) {
			focusclient(client);
			return;
		}
	}
}

/* tab N on the focused monitor, counted from 1 */
void
showtab(const Arg *argument)
{
	Client *tab = tabat(selectedmonitor, argument->integer);
	if (tab)
		selecttab(tab);
}

Client *
tabat(Monitor *monitor, int place)
{
	Client *client;
	wl_list_for_each(client, &clients, link) {
		if (istab(client, monitor) && --place == 0)
			return client;
	}
	return NULL;
}

void
togglefullscreen(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (selected)
		setfullscreen(selected, !selected->isfullscreen);
}
