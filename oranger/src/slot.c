/* Slots: windows claimed by app id, global, placed before the layout runs. */
#include "oranger.h"
#include "client.h"

const char *const slotnames[SLOTCOUNT] = { "", "left", "right", "bottom" };
static char slotapps[SLOTCOUNT][64];
static Client *slotwindows[SLOTCOUNT];
static int sidesshown, bottomshown;

int
slot_named(const char *name)
{
	int slot;
	for (slot = SlotLeft; slot < SLOTCOUNT; slot++)
		if (!strcmp(slotnames[slot], name))
			return slot;
	return SlotNone;
}

void
slot_configure(int slot, const char *app)
{
	snprintf(slotapps[slot], sizeof slotapps[slot], "%s", app);
}

const char *
slot_app(int slot)
{
	return slotapps[slot];
}

Client *
slot_window(int slot)
{
	return slotwindows[slot];
}

int
slot_shown(int slot)
{
	return slot == SlotBottom ? bottomshown : sidesshown;
}

/* A hidden slot window has no tags, so nothing shows or focuses it. */
static void
slot_visibility(int slot)
{
	Client *client = slotwindows[slot];

	if (!client)
		return;
	if (slot_shown(slot) && selectedmonitor && client->monitor != selectedmonitor)
		setmon(client, selectedmonitor, TAGMASK);
	client->tags = slot_shown(slot) ? TAGMASK : 0;
}

/* Called as a window maps: the first window of a slot's app fills it. */
int
slot_claim(Client *client)
{
	int slot;

	for (slot = SlotLeft; slot < SLOTCOUNT; slot++) {
		if (slotwindows[slot] || !*slotapps[slot] || strcmp(slotapps[slot], client_get_appid(client)))
			continue;
		slotwindows[slot] = client;
		client->slot = slot;
		client->isfloating = 0;
		slot_visibility(slot);
		return 1;
	}
	return 0;
}

void
slot_release(Client *client)
{
	if (client->slot)
		slotwindows[client->slot] = NULL;
	client->slot = SlotNone;
}

/* Left and right show and hide together. */
void
slot_toggle(int slot, int shown)
{
	if (slot == SlotBottom) {
		bottomshown = shown;
	} else {
		sidesshown = shown;
		slot_visibility(SlotLeft);
		slot_visibility(SlotRight);
	}
	slot_visibility(SlotBottom);
	if (selectedmonitor) {
		focusclient(focustop(selectedmonitor), 1);
		arrange(selectedmonitor);
	}
}

/* # never names a slot window: it falls back to the last focused window outside one. */
Client *
focusmain(Monitor *monitor)
{
	Client *client;
	wl_list_for_each(client, &focusorder, focuslink)
		if (!client->slot && VISIBLEON(client, monitor))
			return client;
	return NULL;
}

static void
slot_place(int slot, Monitor *monitor, struct wlr_box box)
{
	Client *client = slotwindows[slot];

	if (!client || client->monitor != monitor || !slot_shown(slot))
		return;
	wlr_scene_node_reparent(&client->scene->node, layers[slot == SlotBottom ? LyrFloat : LyrTile]);
	resize(client, box, 0);
}

/* Cuts the shown sides off the window area, leaving main in the configured shape between them. */
void
slot_arrange(Monitor *monitor)
{
	struct wlr_box area = monitor->windowarea, main = area;
	int sidewidth = 0;

	if (sidesshown)
		sidewidth = MAX(0, (area.width - (int)(area.height * slotaspect + 0.5f)) / 2);
	if (sidewidth) {
		main.x += sidewidth;
		main.width -= 2 * sidewidth;
		slot_place(SlotLeft, monitor, (struct wlr_box){area.x, area.y, sidewidth, area.height});
		slot_place(SlotRight, monitor,
				(struct wlr_box){area.x + area.width - sidewidth, area.y, sidewidth, area.height});
	} else if (sidesshown) { /* main already fills a monitor this narrow */
		if (slotwindows[SlotLeft])
			wlr_scene_node_set_enabled(&slotwindows[SlotLeft]->scene->node, 0);
		if (slotwindows[SlotRight])
			wlr_scene_node_set_enabled(&slotwindows[SlotRight]->scene->node, 0);
	}
	slot_place(SlotBottom, monitor, (struct wlr_box){main.x,
			main.y + main.height - (int)(main.height * bottomheight),
			main.width, MAX(1, (int)(main.height * bottomheight))});
	monitor->mainarea = main;
}
