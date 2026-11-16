/* Slots: windows claimed by app id, or layer surfaces by namespace, global, placed before the
 * layout runs. A slot holds one or the other. */
#include "oranger.h"
#include "client.h"

const char *const slotnames[SLOTCOUNT] = { "", "left", "right", "bottom" };
static char slotapps[SLOTCOUNT][64];
static Client *slotwindows[SLOTCOUNT];
static LayerSurface *slotlayers[SLOTCOUNT];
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

LayerSurface *
slot_layer(int slot)
{
	return slotlayers[slot];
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
		if (slotwindows[slot] || slotlayers[slot] || !*slotapps[slot]
				|| strcmp(slotapps[slot], client_get_appid(client)))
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

/* Called as a layer surface is made: the first of a slot's namespace fills it, sized by the slot,
 * not by what it asks for, and with no exclusive zone. */
int
slot_claim_layer(LayerSurface *layer)
{
	int slot;

	for (slot = SlotLeft; slot < SLOTCOUNT; slot++) {
		if (slotwindows[slot] || slotlayers[slot] || !*slotapps[slot]
				|| strcmp(slotapps[slot], layer->layer_surface->namespace))
			continue;
		slotlayers[slot] = layer;
		layer->slot = slot;
		return 1;
	}
	return 0;
}

void
slot_release_layer(LayerSurface *layer)
{
	if (layer->slot)
		slotlayers[layer->slot] = NULL;
	layer->slot = SlotNone;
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

/* Sized even while hidden, so it has its first configure and is ready when shown. */
static void
slot_place_layer(int slot, Monitor *monitor, struct wlr_box box)
{
	LayerSurface *layer = slotlayers[slot];
	struct wlr_layer_surface_v1 *surface = layer ? layer->layer_surface : NULL;

	if (!layer || layer->monitor != monitor || !surface->initialized)
		return;
	if (surface->current.actual_width != (uint32_t)MAX(1, box.width)
			|| surface->current.actual_height != (uint32_t)MAX(1, box.height))
		wlr_layer_surface_v1_configure(surface, MAX(1, box.width), MAX(1, box.height));
	wlr_scene_node_set_position(&layer->scene->node, box.x, box.y);
	wlr_scene_node_set_enabled(&layer->scene->node, layer->mapped && slot_shown(slot) && box.width);
}

/* Cuts the shown sides off the window area, leaving main in the configured shape between them. */
void
slot_arrange(Monitor *monitor)
{
	struct wlr_box area = monitor->windowarea, main = area;
	int sidewidth = MAX(0, (area.width - (int)(area.height * slotaspect + 0.5f)) / 2);
	struct wlr_box left = {area.x, area.y, sidewidth, area.height};
	struct wlr_box right = {area.x + area.width - sidewidth, area.y, sidewidth, area.height};

	slot_place_layer(SlotLeft, monitor, left);
	slot_place_layer(SlotRight, monitor, right);
	if (sidesshown && sidewidth) {
		main.x += sidewidth;
		main.width -= 2 * sidewidth;
		slot_place(SlotLeft, monitor, left);
		slot_place(SlotRight, monitor, right);
	} else if (sidesshown) { /* main already fills a monitor this narrow */
		if (slotwindows[SlotLeft])
			wlr_scene_node_set_enabled(&slotwindows[SlotLeft]->scene->node, 0);
		if (slotwindows[SlotRight])
			wlr_scene_node_set_enabled(&slotwindows[SlotRight]->scene->node, 0);
	}
	slot_place(SlotBottom, monitor, (struct wlr_box){main.x,
			main.y + main.height - (int)(main.height * bottomheight),
			main.width, MAX(1, (int)(main.height * bottomheight))});
	slot_place_layer(SlotBottom, monitor, (struct wlr_box){main.x,
			main.y + main.height - (int)(main.height * bottomheight),
			main.width, MAX(1, (int)(main.height * bottomheight))});
	monitor->mainarea = main;
}
