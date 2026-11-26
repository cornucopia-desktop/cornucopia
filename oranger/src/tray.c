/* See LICENSE file for copyright and license details. */
#include "oranger.h"

/* The left and right trays: under the status bar, beside the tab row and the window area. */

static void
drawtray(Monitor *monitor, int side)
{
	Tray *tray = &monitor->trays[side];
	PixelBuffer *buffer;

	if (!tray->box.width || !tray->box.height)
		return;
	buffer = createpixels(tray->box, monitor->wlr_output->scale);
	fill(buffer, (struct wlr_box){ 0, 0, buffer->width, buffer->height }, scheme[0x1]);
	drawitems(monitor, side, buffer);
	showpixels(tray->buffer, buffer, tray->box);
	wlr_scene_buffer_set_opacity(tray->buffer, trayopacity);
}

/* a shown tray takes its width from the area's side */
static void
placetray(Monitor *monitor, int side, struct wlr_box *area)
{
	Tray *tray = &monitor->trays[side];

	wlr_scene_node_set_enabled(&tray->buffer->node, !tray->hidden);
	if (tray->hidden)
		return;
	tray->box = *area;
	tray->box.width = MIN(area->width, (int)(traywidths[side] * monitor->geometry.width + 0.5));
	if (side == TrayLeft)
		area->x += tray->box.width;
	else
		tray->box.x = area->x + area->width - tray->box.width;
	area->width -= tray->box.width;
	drawtray(monitor, side);
}

void
placetrays(Monitor *monitor, struct wlr_box *area)
{
	placetray(monitor, TrayLeft, area);
	placetray(monitor, TrayRight, area);
	pushitems();
}

void
drawtrays(void)
{
	Monitor *monitor;
	int side;
	wl_list_for_each(monitor, &monitors, link) {
		for (side = TrayLeft; side <= TrayRight; side++) {
			if (monitor->wlr_output->enabled && !monitor->trays[side].hidden)
				drawtray(monitor, side);
		}
	}
}

/* the shown tray under a layout point */
int
trayat(Monitor *monitor, double x, double y, int *side)
{
	for (*side = TrayLeft; *side <= TrayRight; (*side)++) {
		if (!monitor->trays[*side].hidden && wlr_box_contains_point(&monitor->trays[*side].box, x, y))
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
