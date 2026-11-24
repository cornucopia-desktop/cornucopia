/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static void focusmonitor(Monitor *monitor);
static void showtag(uint32_t tag);

/* the focused tag before the last switch, for viewprevious; sway's prev_workspace_name */
static uint32_t previoustag;

void
chvt(const Arg *argument)
{
	wlr_session_change_vt(session, argument->unsignedinteger);
}


void
quit(const Arg *argument)
{
	wl_display_terminate(display);
}

void
spawn(const Arg *argument)
{
	if (fork() == 0) {
		dup2(STDERR_FILENO, STDOUT_FILENO);
		setsid();
		execvp(((char **)argument->pointer)[0], (char **)argument->pointer);
		die("oranger: execvp %s failed:", ((char **)argument->pointer)[0]);
	}
}

/* sway's seat_set_focus with mouse_warping output: the cursor follows the
 * focus to another output, or sloppy focus would take it straight back */
void
focusmonitor(Monitor *monitor)
{
	Client *client;

	selectedmonitor = monitor;
	client = focustop(monitor);
	focusclient(client);
	if (wlr_box_contains_point(&monitor->geometry, cursor->x, cursor->y))
		return;
	if (client)
		wlr_cursor_warp_closest(cursor, NULL, client->geometry.x + client->geometry.width / 2.0,
				client->geometry.y + client->geometry.height / 2.0);
	else
		wlr_cursor_warp_closest(cursor, NULL, monitor->geometry.x + monitor->geometry.width / 2.0,
				monitor->geometry.y + monitor->geometry.height / 2.0);
}

void
focusmon(const Arg *argument)
{
	int index = 0, monitorcount = wl_list_length(&monitors);

	if (!monitorcount)
		return;
	do /* don't switch to disabled mons */
		selectedmonitor = dirtomon(argument->integer);
	while (!selectedmonitor->wlr_output->enabled && index++ < monitorcount);
	focusmonitor(selectedmonitor);
}

/* sway's workspace_switch: a tag that lives on another monitor is shown there
 * and that monitor takes the focus; a free tag opens on the focused one */
void
showtag(uint32_t tag)
{
	Monitor *home = taghome(tag);
	Monitor *monitor = home ? home : selectedmonitor;

	if (!monitor || (monitor == selectedmonitor && monitor->tag == tag && !monitor->showsall))
		return;
	if (selectedmonitor && selectedmonitor->tag != tag)
		previoustag = selectedmonitor->tag;
	monitor->tag = tag;
	monitor->showsall = 0;
	focusmonitor(monitor);
	arrange(monitor);
	printstatus();
}

/* sway's move container to workspace: the window goes wherever its new tag lives */
void
tag(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	uint32_t tag = argument->unsignedinteger & TAGMASK;
	Monitor *home = taghome(tag);

	if (!selected || !ONETAG(tag) || tag == selected->tag)
		return;
	if (home && home != selected->monitor) {
		setmon(selected, home, tag);
	} else {
		selected->tag = tag;
		focusclient(focustop(selectedmonitor));
		arrange(selectedmonitor);
	}
	printstatus();
}

/* The monitor a tag lives on: the one showing it, else the one holding its
 * windows, else the one whose :tags has it. A tag with none is free. */
Monitor *
taghome(uint32_t tag)
{
	Monitor *monitor;
	Client *client;

	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled && monitor->tag == tag)
			return monitor;
	}
	wl_list_for_each(client, &clients, link) {
		if (client->tag == tag && client->monitor)
			return client->monitor;
	}
	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled && (monitor->assignedtags & tag))
			return monitor;
	}
	return NULL;
}

/* sway's move container to output: the window takes that monitor's tag */
void
tagmon(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	Monitor *monitor = dirtomon(argument->integer);

	if (selected && monitor)
		setmon(selected, monitor, monitor->tag);
}

void
view(const Arg *argument)
{
	uint32_t tag = argument->unsignedinteger & TAGMASK;

	if (ONETAG(tag))
		showtag(tag);
}

void
viewall(const Arg *argument)
{
	if (!selectedmonitor)
		return;
	selectedmonitor->showsall = 1;
	focusclient(focustop(selectedmonitor));
	arrange(selectedmonitor);
	printstatus();
}

/* sway's workspace back_and_forth */
void
viewprevious(const Arg *argument)
{
	if (previoustag)
		showtag(previoustag);
}

/* The tags a monitor shows: its one tag, or with showsall every tag that lives on it. */
uint32_t
visibletags(Monitor *monitor)
{
	Client *client;
	uint32_t tags = monitor->tag;

	if (!monitor->showsall)
		return tags;
	wl_list_for_each(client, &clients, link) {
		if (client->monitor == monitor)
			tags |= client->tag;
	}
	return tags;
}
