/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "items.h"

/* Tray items (decision 10) push each other apart at the main monitor's sizes, and every monitor
 * draws the same places. An item is its icon, 12.7 mm square, over a label row twice as wide. */

#define STEPMILLISECONDS 16
#define STEPLIMIT 600 /* items that cannot all fit stop pushing after ten seconds */
#define STIFFNESS 0.2
#define STILL 1e-5

ItemList itemlists[2];

static enum { Settled, Settling } pushstate;
static int steps;
static struct wl_event_source *stepsource;

/* in the monitor's pixels: 12.7 mm by its form's :mm or its own size, else two cells */
static int
itempixels(Monitor *monitor)
{
	struct wlr_output *output = monitor->wlr_output;
	int millimeters = monitor->hasmm ? monitor->mm : output->phys_width;
	if (millimeters > 0)
		return MAX(1, (int)(12.7 * output->width / millimeters + 0.5));
	return MAX(1, (int)(2 * (float)cellheight * output->scale + 0.5f));
}

static int
labelpixels(Monitor *monitor)
{
	return monitor->fontloaded ? (int)monitor->font.cell_height : 0;
}

static char *
percentdecode(const char *text)
{
	char *result = ecalloc(strlen(text) + 1, 1), *out = result;
	unsigned int value;

	for (; *text; text++) {
		if (*text == '%' && sscanf(text + 1, "%2x", &value) == 1) {
			*out++ = (char)value;
			text += 2;
		} else {
			*out++ = *text;
		}
	}
	return result;
}

/* a file:// URI is a path item, anything else a link item */
Item
makeitem(const char *uri, double x, double y)
{
	Item item = { .uri = strdup(uri), .x = x, .y = y };
	const char *slash;

	if (!strncmp(uri, "file://", 7) && (slash = strchr(uri + 7, '/'))) {
		item.kind = ItemPath;
		item.path = percentdecode(slash);
		item.label = strdup(strrchr(item.path, '/')[1] ? strrchr(item.path, '/') + 1 : item.path);
	} else {
		item.kind = ItemLink;
		item.label = strdup(strstr(uri, "://") ? strstr(uri, "://") + 3 : uri);
	}
	return item;
}

void
freeitems(ItemList *list)
{
	size_t index;
	for (index = 0; index < list->count; index++) {
		free(list->items[index].uri);
		free(list->items[index].path);
		free(list->items[index].label);
	}
	free(list->items);
	list->items = NULL;
	list->count = 0;
}

static void
bounce(double *place, double *velocity, double half)
{
	if (half >= 0.5) {
		*place = 0.5;
		*velocity = 0;
	} else if (*place < half || *place > 1 - half) {
		*place = *place < half ? half : 1 - half;
		*velocity = 0;
	}
}

/* One step of the push, half the item's size given as fractions of the tray. Returns whether
 * anything still moves. */
static int
pushstep(ItemList *list, double halfwidth, double halfheight)
{
	Item *first, *second;
	double offsetx, offsety, overlapx, overlapy, push, formerx, formery;
	int moving = 0;

	for (first = list->items; first < list->items + list->count; first++) {
		for (second = first + 1; second < list->items + list->count; second++) {
			offsetx = second->x - first->x;
			offsety = second->y - first->y;
			overlapx = 2 * halfwidth - fabs(offsetx);
			overlapy = 2 * halfheight - fabs(offsety);
			if (overlapx <= 0 || overlapy <= 0)
				continue;
			if (overlapx / halfwidth < overlapy / halfheight) {
				push = STIFFNESS * overlapx / 2 * (offsetx < 0 ? -1 : 1);
				first->velocityx -= push;
				second->velocityx += push;
			} else {
				push = STIFFNESS * overlapy / 2 * (offsety < 0 ? -1 : 1);
				first->velocityy -= push;
				second->velocityy += push;
			}
		}
	}
	for (first = list->items; first < list->items + list->count; first++) {
		if (fabs(first->velocityx) < STILL && fabs(first->velocityy) < STILL)
			first->velocityx = first->velocityy = 0;
		formerx = first->x;
		formery = first->y;
		first->x += first->velocityx;
		first->y += first->velocityy;
		bounce(&first->x, &first->velocityx, halfwidth);
		bounce(&first->y, &first->velocityy, halfheight);
		first->velocityx *= 1 - trayfriction;
		first->velocityy *= 1 - trayfriction;
		if (first->x != formerx || first->y != formery)
			moving = list->moved = 1;
	}
	return moving;
}

static void
settle(void)
{
	int side;
	pushstate = Settled;
	for (side = TrayLeft; side <= TrayRight; side++) {
		if (itemlists[side].moved)
			writeitems(side);
	}
}

/* the push runs at the main monitor's sizes */
static int
step(void *data)
{
	Monitor *mainmonitor = taghome(1);
	struct wlr_box *box;
	double halfwidth, halfheight;
	int side, moving = 0;

	if (!mainmonitor) {
		settle();
		return 0;
	}
	loadfont(mainmonitor);
	for (side = TrayLeft; side <= TrayRight; side++) {
		box = &mainmonitor->trays[side].box;
		if (!box->width || !box->height)
			continue;
		halfwidth = itempixels(mainmonitor) / (box->width * mainmonitor->wlr_output->scale);
		halfheight = (itempixels(mainmonitor) + labelpixels(mainmonitor)) / 2.0
				/ (box->height * mainmonitor->wlr_output->scale);
		moving |= pushstep(&itemlists[side], halfwidth, halfheight);
	}
	if (moving)
		drawtrays();
	if (moving && ++steps < STEPLIMIT)
		wl_event_source_timer_update(stepsource, STEPMILLISECONDS);
	else
		settle();
	return 0;
}

void
pushitems(void)
{
	if (pushstate == Settling)
		return;
	if (!stepsource)
		stepsource = wl_event_loop_add_timer(event_loop, step, NULL);
	pushstate = Settling;
	steps = 0;
	wl_event_source_timer_update(stepsource, 1);
}

/* each item where the push left it, kept inside the tray */
void
drawitems(Monitor *monitor, int side, PixelBuffer *buffer)
{
	ItemList *list = &itemlists[side];
	const icons_image *image;
	const Item *item;
	int size, width, height, left, top, columns, cellwidth, length;

	loadfont(monitor);
	size = itempixels(monitor);
	width = 2 * size;
	height = size + labelpixels(monitor);
	for (item = list->items; item < list->items + list->count; item++) {
		left = MAX(0, MIN((int)(item->x * buffer->width) - width / 2, buffer->width - width));
		top = MAX(0, MIN((int)(item->y * buffer->height) - height / 2, buffer->height - height));
		image = item->kind == ItemPath ? pathicon(item->path, size) : namedicon("text-html", size);
		if (image)
			drawimage(buffer, image, left + (width - image->width) / 2, top + (size - image->height) / 2);
		if (!monitor->fontloaded)
			continue;
		cellwidth = (int)monitor->font.cell_width;
		columns = width / cellwidth;
		length = MIN(labellength(item->label), columns);
		drawlabel(buffer, &monitor->font, item->label, left + (width - length * cellwidth) / 2, top + size,
				columns, scheme[0x5]);
	}
}

void
stoppush(void)
{
	if (stepsource)
		wl_event_source_remove(stepsource);
	stepsource = NULL;
	pushstate = Settled;
}
