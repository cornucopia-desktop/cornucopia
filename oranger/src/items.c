/* See LICENSE file for copyright and license details. */
#include <ctype.h>
#include "oranger.h"
#include "items.h"

/* Tray items (decision 10) push each other apart at the main monitor's sizes, and every monitor
 * draws the same places. An item is its icon, 12.7 mm square, over a label row twice as wide. */

#define STEPMILLISECONDS 16
#define STEPLIMIT 600 /* items that cannot all fit stop pushing after ten seconds */
#define STIFFNESS 0.2
#define STILL 1e-5
#define DRAGPIXELS 5 /* a press that moves further drags the item; less is a click */
#define DOUBLEMILLISECONDS 400 /* two right presses on one item this close remove it, as GTK's double click */

ItemList itemlists[2];

static enum { Settled, Settling } pushstate;
static int steps;
static struct wl_event_source *stepsource;
static struct {
	enum { Free, Pressed, Moving, Dropped } state; /* Dropped: let go, still pinned until the push settles */
	int side;
	size_t index;
	uint32_t button; /* BTN_LEFT moves, BTN_RIGHT copies */
	struct wlr_box tray; /* the pressed tray, layout-relative */
	double startx, starty;
} hold;
static struct {
	enum { NoRightPress, RightPressed } state;
	int side;
	size_t index;
	uint32_t time;
} rightpress;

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
	char digits[3] = { 0 };

	for (; *text; text++) {
		if (text[0] == '%' && isxdigit((unsigned char)text[1]) && isxdigit((unsigned char)text[2])) {
			digits[0] = text[1];
			digits[1] = text[2];
			*out++ = (char)strtoul(digits, NULL, 16);
			text += 2;
		} else {
			*out++ = *text;
		}
	}
	return result;
}

void
fileuri(char uri[URIMAX], const char *path)
{
	char *out = uri + sprintf(uri, "file://");

	for (; *path; path++) {
		if (isalnum((unsigned char)*path) || strchr("/-._~", *path))
			*out++ = *path;
		else
			out += sprintf(out, "%%%02X", (unsigned char)*path);
	}
	*out = '\0';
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

/* One step of the push, half the item's size given as fractions of the tray. A pinned item, the
 * one dragged, pushes but is not pushed, only kept inside. Returns whether anything still moves. */
static int
pushstep(ItemList *list, double halfwidth, double halfheight, const Item *pinned)
{
	Item *first, *second;
	double offsetx, offsety, overlapx, overlapy, push, formerx, formery, firstshare, secondshare;
	int moving = 0;

	for (first = list->items; first < list->items + list->count; first++) {
		for (second = first + 1; second < list->items + list->count; second++) {
			offsetx = second->x - first->x;
			offsety = second->y - first->y;
			overlapx = 2 * halfwidth - fabs(offsetx);
			overlapy = 2 * halfheight - fabs(offsety);
			if (overlapx <= 0 || overlapy <= 0)
				continue;
			firstshare = first == pinned ? 0 : second == pinned ? 1 : 0.5;
			secondshare = second == pinned ? 0 : first == pinned ? 1 : 0.5;
			if (overlapx / halfwidth < overlapy / halfheight) {
				push = STIFFNESS * overlapx * (offsetx < 0 ? -1 : 1);
				first->velocityx -= push * firstshare;
				second->velocityx += push * secondshare;
			} else {
				push = STIFFNESS * overlapy * (offsety < 0 ? -1 : 1);
				first->velocityy -= push * firstshare;
				second->velocityy += push * secondshare;
			}
		}
	}
	for (first = list->items; first < list->items + list->count; first++) {
		if (first == pinned || (fabs(first->velocityx) < STILL && fabs(first->velocityy) < STILL))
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
	if (hold.state == Dropped)
		hold.state = Free;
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
	const Item *pinned;
	double halfwidth, halfheight;
	int side, moving = 0;

	if (!mainmonitor) {
		settle();
		return 0;
	}
	loadfont(mainmonitor);
	for (side = TrayLeft; side <= TrayRight; side++) {
		box = &mainmonitor->trays[side].box;
		if (sideforms[side].holds != HoldsTray || !box->width || !box->height)
			continue;
		halfwidth = itempixels(mainmonitor) / (box->width * mainmonitor->wlr_output->scale);
		halfheight = (itempixels(mainmonitor) + labelpixels(mainmonitor)) / 2.0
				/ (box->height * mainmonitor->wlr_output->scale);
		pinned = (hold.state == Moving || hold.state == Dropped) && hold.side == side
				? &itemlists[side].items[hold.index] : NULL;
		if (pushstep(&itemlists[side], halfwidth, halfheight, pinned)) {
			moving = 1;
			staletray(side);
		}
	}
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

/* where an item is drawn in a tray's pixels, width by height, kept inside them; the font loaded */
static struct wlr_box
itembox(Monitor *monitor, const Item *item, int width, int height)
{
	struct wlr_box box = { .width = 2 * itempixels(monitor), .height = itempixels(monitor) + labelpixels(monitor) };
	box.x = MAX(0, MIN((int)(item->x * width) - box.width / 2, width - box.width));
	box.y = MAX(0, MIN((int)(item->y * height) - box.height / 2, height - box.height));
	return box;
}

void
drawitems(Monitor *monitor, int side, PixelBuffer *buffer)
{
	ItemList *list = &itemlists[side];
	const raster_image *image;
	const Item *item;
	struct wlr_box box;
	int size, columns, cellwidth, length;

	loadfont(monitor);
	size = itempixels(monitor);
	for (item = list->items; item < list->items + list->count; item++) {
		box = itembox(monitor, item, buffer->width, buffer->height);
		image = item->kind == ItemPath ? pathicon(item->path, size) : namedicon("text-html", size);
		if (image)
			drawimage(buffer, image, box.x + (box.width - image->width) / 2, box.y + (size - image->height) / 2);
		if (!monitor->fontloaded)
			continue;
		cellwidth = (int)monitor->font.cell_width;
		columns = box.width / cellwidth;
		length = MIN(labellength(item->label), columns);
		drawlabel(buffer, monitor, item->label, box.x + (box.width - length * cellwidth) / 2, box.y + size,
				columns, scheme[0x5]);
	}
}

int
hasitems(int side)
{
	return itemlists[side].count > 0;
}

/* Items came, left or were renamed: their folders are watched and the push runs. One call serves
 * any number of them. */
void
itemschanged(void)
{
	watchfolders();
	pushitems();
}

/* A dropped URI: a new item at x, y, or the one already in the tray moved there. itemschanged is
 * due after the last one. */
void
additem(int side, const char *uri, double x, double y)
{
	ItemList *list = &itemlists[side];
	Item *item;

	for (item = list->items; item < list->items + list->count && strcmp(item->uri, uri); item++)
		;
	if (item == list->items + list->count) {
		list->items = erealloc(list->items, (list->count + 1) * sizeof(*list->items));
		item = &list->items[list->count++];
		*item = makeitem(uri, x, y);
	}
	item->x = x;
	item->y = y;
	item->velocityx = item->velocityy = 0;
	list->moved = 1;
	staletray(side);
}

/* the item under a layout point, the one drawn last on top; returns whether one was there */
static int
itemat(Monitor *monitor, int side, double x, double y, size_t *index)
{
	struct wlr_box tray = monitor->trays[side].box, box;
	float scale = monitor->wlr_output->scale;
	int width = scaled(tray.width, scale), height = scaled(tray.height, scale);

	loadfont(monitor);
	for (*index = itemlists[side].count; (*index)-- > 0;) {
		box = itembox(monitor, &itemlists[side].items[*index], width, height);
		if (wlr_box_contains_point(&box, (x - tray.x) * scale, (y - tray.y) * scale))
			return 1;
	}
	return 0;
}

/* a press on an item holds it; returns whether one was there */
int
pressitem(Monitor *monitor, int side, double x, double y, uint32_t button)
{
	size_t index;

	if (!itemat(monitor, side, x, y, &index))
		return 0;
	hold.state = Pressed;
	hold.side = side;
	hold.index = index;
	hold.button = button;
	hold.tray = monitor->trays[side].box;
	hold.startx = x;
	hold.starty = y;
	return 1;
}

/* itemschanged is due after the last one */
void
takeout(int side, size_t index)
{
	ItemList *list = &itemlists[side];
	Item *item = &list->items[index];

	free(item->uri);
	free(item->path);
	free(item->label);
	memmove(item, item + 1, (list->count - index - 1) * sizeof(*item));
	list->count--;
	list->moved = 1;
	forgethold(side);
	staletray(side);
}

static void
removeitem(int side, size_t index)
{
	takeout(side, index);
	itemschanged();
}

static int
findindex(int side, const char *uri, size_t *index)
{
	for (*index = 0; *index < itemlists[side].count; (*index)++) {
		if (!strcmp(itemlists[side].items[*index].uri, uri))
			return 1;
	}
	return 0;
}

/* the item of that URI, when the side has it */
void
removeuri(int side, const char *uri)
{
	size_t index;
	if (findindex(side, uri, &index))
		removeitem(side, index);
}

/* the item of that URI, when the side has it as a link; a path item leaves with its file */
void
removelink(int side, const char *uri)
{
	size_t index;
	if (findindex(side, uri, &index) && itemlists[side].items[index].kind == ItemLink)
		removeitem(side, index);
}

/* Path items of the old path take the new one, where they lie; ones already at the new path
 * leave, as the renamed file replaced theirs. Returns whether there were any; then itemschanged
 * is due. */
int
renameitems(const char *oldpath, const char *newpath)
{
	char uri[URIMAX];
	ItemList *list;
	Item *item;
	size_t index;
	int side, changed = 0, watch;

	fileuri(uri, newpath);
	for (side = TrayLeft; side <= TrayRight; side++) {
		list = &itemlists[side];
		for (index = list->count; index-- > 0;) {
			if (list->items[index].kind == ItemPath && !strcmp(list->items[index].path, newpath)) {
				takeout(side, index);
				changed = 1;
			}
		}
		for (item = list->items; item < list->items + list->count; item++) {
			if (item->kind != ItemPath || strcmp(item->path, oldpath))
				continue;
			free(item->uri);
			free(item->path);
			free(item->label);
			watch = item->watch;
			*item = makeitem(uri, item->x, item->y);
			item->watch = watch;
			list->moved = changed = 1;
			staletray(side);
		}
	}
	return changed;
}

/* The second right press on one item within DOUBLEMILLISECONDS removes it; returns whether it did. */
int
rightpressitem(Monitor *monitor, int side, double x, double y, uint32_t time)
{
	size_t index;

	if (!itemat(monitor, side, x, y, &index)) {
		rightpress.state = NoRightPress;
	} else if (rightpress.state == RightPressed && rightpress.side == side && rightpress.index == index
			&& time - rightpress.time <= DOUBLEMILLISECONDS) {
		rightpress.state = NoRightPress;
		removeitem(side, index);
		return 1;
	} else {
		rightpress.state = RightPressed;
		rightpress.side = side;
		rightpress.index = index;
		rightpress.time = time;
	}
	return 0;
}

/* the item's icon alone, at the monitor's item size, for the pointer to carry */
static PixelBuffer *
itempicture(Monitor *monitor, const Item *item)
{
	int size = itempixels(monitor);
	const raster_image *image = item->kind == ItemPath ? pathicon(item->path, size) : namedicon("text-html", size);
	return image ? imagepixels(image) : NULL;
}

/* Once the press has moved far enough, a left-held item follows the pointer inside its tray and
 * leaves it as a drag that moves; a right-held one leaves at once, as a drag that copies. Returns
 * whether the drag began, the pointer the seat's from then on. */
int
moveitem(double x, double y)
{
	Item *item;

	if (hold.state == Free || (hold.state == Pressed
			&& hypot(x - hold.startx, y - hold.starty) < DRAGPIXELS))
		return 0;
	item = &itemlists[hold.side].items[hold.index];
	if (hold.button == BTN_RIGHT || !wlr_box_contains_point(&hold.tray, x, y)) {
		if (!selectedmonitor || !dragitemout(hold.side, item->uri, hold.button == BTN_RIGHT
				? WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY : WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE,
				itempicture(selectedmonitor, item), selectedmonitor->wlr_output->scale))
			return 0;
		rightpress.state = NoRightPress;
		hold.state = Free;
		pushitems();
		return 1;
	}
	hold.state = Moving;
	item->x = MIN(1, MAX(0, (x - hold.tray.x) / hold.tray.width));
	item->y = MIN(1, MAX(0, (y - hold.tray.y) / hold.tray.height));
	itemlists[hold.side].moved = 1;
	staletray(hold.side);
	pushitems();
	return 0;
}

/* by (tray :click): xdg-open, the socket's tray/open, or both */
static void
clickitem(const Item *item, int side)
{
	if (trayclick & ClickOpen)
		spawn(&(Arg){ .pointer = (const char *[]){ "xdg-open", item->uri, NULL } });
	if (trayclick & ClickRequest)
		reporttrayopen(item->uri, side);
}

/* a left-held item never moved was clicked; a moved one stays where it is let go */
void
releaseitem(void)
{
	if (hold.state == Pressed && hold.button == BTN_LEFT)
		clickitem(&itemlists[hold.side].items[hold.index], hold.side);
	hold.state = hold.state == Moving ? Dropped : Free;
	pushitems();
}

/* the side's items changed, so the held one and a first right press may point elsewhere */
void
forgethold(int side)
{
	if (hold.side == side)
		hold.state = Free;
	if (rightpress.side == side)
		rightpress.state = NoRightPress;
}

void
stoppush(void)
{
	if (stepsource)
		wl_event_source_remove(stepsource);
	stepsource = NULL;
	pushstate = Settled;
}
