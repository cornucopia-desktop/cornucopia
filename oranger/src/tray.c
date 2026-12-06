/* See LICENSE file for copyright and license details. */
#include "oranger.h"

/* The left and right sides: under the status bar, beside the tab row and the window area. Each holds
 * a tray of items, an app's layer surface, or nothing. */

static int
sideshown(const Monitor *monitor, int side)
{
	return sideforms[side].holds != HoldsNothing && !monitor->trays[side].hidden;
}

/* an app's side shows its background while the app is away */
static void
drawtray(Monitor *monitor, int side)
{
	Tray *tray = &monitor->trays[side];
	PixelBuffer *buffer;

	if (!tray->box.width || !tray->box.height)
		return;
	buffer = createpixels(tray->box, monitor->wlr_output->scale);
	fill(buffer, (struct wlr_box){ 0, 0, buffer->width, buffer->height }, scheme[0x1]);
	if (sideforms[side].holds == HoldsTray)
		drawitems(monitor, side, buffer);
	showpixels(tray->buffer, buffer, tray->box);
	wlr_scene_buffer_set_opacity(tray->buffer, trayopacity);
}

/* Half of the width a window area of (windows :aspect) leaves, counting both sides shown, so hiding
 * one only widens the windows; at least (windows :least-side) cells, at most half the area. */
static int
sidewidth(const struct wlr_box *area)
{
	double windowwidth = windowaspect * (area->height - MIN((int)cellheight, area->height));
	int width = windowwidth < area->width ? (int)((area->width - windowwidth) / 2) : 0;

	width = MAX(width, leastsidecells * (int)cellheight / 2);
	return MIN(width, area->width / 2);
}

static void
placetray(Monitor *monitor, int side, int width, LayerSurface *app, struct wlr_box *area)
{
	Tray *tray = &monitor->trays[side];
	int shown = sideshown(monitor, side);

	tray->box = *area;
	tray->box.width = width;
	if (side == TrayRight)
		tray->box.x = area->x + area->width - width;
	wlr_scene_node_set_enabled(&tray->buffer->node, shown);
	if (app)
		placesideapp(app, tray->box, shown);
	if (!shown)
		return;
	if (side == TrayLeft)
		area->x += width;
	area->width -= width;
	drawtray(monitor, side);
}

void
placetrays(Monitor *monitor, struct wlr_box *area, LayerSurface *const apps[2])
{
	int width = sidewidth(area);

	placetray(monitor, TrayLeft, width, apps[TrayLeft], area);
	placetray(monitor, TrayRight, width, apps[TrayRight], area);
	pushitems();
}

void
drawtrays(void)
{
	Monitor *monitor;
	int side;
	wl_list_for_each(monitor, &monitors, link) {
		for (side = TrayLeft; side <= TrayRight; side++) {
			if (monitor->wlr_output->enabled && sideshown(monitor, side))
				drawtray(monitor, side);
		}
	}
}

/* the shown tray of items under a layout point */
int
trayat(Monitor *monitor, double x, double y, int *side)
{
	for (*side = TrayLeft; *side <= TrayRight; (*side)++) {
		if (sideforms[*side].holds == HoldsTray && sideshown(monitor, *side)
				&& wlr_box_contains_point(&monitor->trays[*side].box, x, y))
			return 1;
	}
	return 0;
}

/* (:tray left): on the focused monitor, or on all of them by (tray :toggle) */
void
toggletray(const Arg *argument)
{
	Monitor *monitor;
	int side = (int)argument->unsignedinteger, hidden;

	if (!selectedmonitor)
		return;
	hidden = !selectedmonitor->trays[side].hidden;
	wl_list_for_each(monitor, &monitors, link) {
		if (traytoggle == ToggleAll || monitor == selectedmonitor) {
			monitor->trays[side].hidden = hidden;
			arrangelayers(monitor);
		}
	}
}
