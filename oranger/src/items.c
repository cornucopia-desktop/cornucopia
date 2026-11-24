/* See LICENSE file for copyright and license details. */
#include <limits.h>
#include <sys/inotify.h>
#include "oranger.h"
#include "forms.h"

/* Tray items (decision 10): each side's URIs and their settled places, as fractions of the tray,
 * in $XDG_STATE_HOME/oranger/tray-SIDE.conf. Items push each other apart at the main monitor's
 * sizes, and every monitor draws the same places. An item is its icon, 12.7 mm square, over a
 * label row twice as wide. */

#define STEPMILLISECONDS 16
#define STEPLIMIT 600 /* items that cannot all fit stop pushing after ten seconds */
#define STIFFNESS 0.2
#define STILL 1e-5

typedef enum { ItemPath, ItemLink } ItemKind;

typedef struct {
	ItemKind kind;
	char *uri;
	char *path; /* decoded; path items only */
	char *label;
	double x, y; /* the center */
	double velocityx, velocityy;
} Item;

typedef struct {
	Item *items;
	size_t count;
	char path[PATH_MAX + 32];
	char *written; /* the file's text as last read or written, so a write of ours is not read back */
	int moved;     /* places changed since */
} ItemList;

static ItemList lists[2];
static const char *const sidenames[] = { "left", "right" };
static enum { Settled, Settling } pushstate;
static int steps;
static int watchdescriptor = -1;
static struct wl_event_source *watchsource, *stepsource;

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
static Item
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

static void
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

static int
fraction(const char *text, double *value)
{
	char *end;
	*value = strtod(text, &end);
	return *text && !*end && *value >= 0 && *value <= 1;
}

/* An item without a place starts at the top middle and is pushed from there. */
static void
readitems(int side)
{
	ItemList *list = &lists[side];
	char *text = readwhole(list->path);
	const forms_value *all, *form;
	forms_file *file;
	const char *uri;
	double x, y;
	uint32_t index;

	if (!text)
		text = strdup("");
	if (list->written && !strcmp(text, list->written)) {
		free(text);
		return;
	}
	file = forms_read_text(list->path, text);
	if (forms_problem(file))
		fprintf(stderr, "oranger: %s\n", forms_problem(file));
	freeitems(list);
	all = forms_all(file);
	for (index = 0; index < all->length; index++) {
		form = &all->items[index];
		if (strcmp(forms_kind(form), "item") || !*(uri = forms_field_text(file, form, "uri")))
			continue;
		if (!fraction(forms_field_text(file, form, "x"), &x) || !fraction(forms_field_text(file, form, "y"), &y)) {
			x = 0.5;
			y = 0;
		}
		list->items = erealloc(list->items, (list->count + 1) * sizeof(*list->items));
		list->items[list->count++] = makeitem(uri, x, y);
	}
	forms_close(file);
	free(list->written);
	list->written = text;
	list->moved = 0;
	drawtrays();
	pushitems();
}

/* written beside the file and renamed over it; " and \ are percent-encoded, as a URI allows */
static void
writeitems(int side)
{
	ItemList *list = &lists[side];
	char *text = NULL, temporary[PATH_MAX + 40];
	size_t length = 0, index;
	const char *at;
	FILE *stream = open_memstream(&text, &length);

	if (!stream)
		return;
	fputs("; oranger's tray items: it rewrites this file as they move\n", stream);
	for (index = 0; index < list->count; index++) {
		fputs("(item :uri \"", stream);
		for (at = list->items[index].uri; *at; at++) {
			if (*at == '"' || *at == '\\')
				fprintf(stream, "%%%02X", (unsigned char)*at);
			else
				fputc(*at, stream);
		}
		fprintf(stream, "\" :x %.4f :y %.4f)\n", list->items[index].x, list->items[index].y);
	}
	fclose(stream);

	snprintf(temporary, sizeof(temporary), "%s.new", list->path);
	if (!(stream = fopen(temporary, "w")) || fputs(text, stream) == EOF || fclose(stream) == EOF
			|| rename(temporary, list->path)) {
		fprintf(stderr, "oranger: cannot write %s\n", list->path);
		unlink(temporary);
		free(text);
		return;
	}
	free(list->written);
	list->written = text;
	list->moved = 0;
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
		if (lists[side].moved)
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
		moving |= pushstep(&lists[side], halfwidth, halfheight);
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
	if (!stepsource || pushstate == Settling)
		return;
	pushstate = Settling;
	steps = 0;
	wl_event_source_timer_update(stepsource, 1);
}

static int
changed(int descriptor, uint32_t mask, void *data)
{
	char events[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
	const struct inotify_event *event;
	char name[32];
	ssize_t length;
	char *at;
	int side;

	while ((length = read(descriptor, events, sizeof(events))) > 0) {
		for (at = events; at < events + length; at += sizeof(*event) + event->len) {
			event = (const struct inotify_event *)at;
			for (side = TrayLeft; side <= TrayRight; side++) {
				snprintf(name, sizeof(name), "tray-%s.conf", sidenames[side]);
				if (event->len && !strcmp(event->name, name))
					readitems(side);
			}
		}
	}
	return 0;
}

/* $XDG_STATE_HOME/oranger, made when missing, and watched */
void
openitems(void)
{
	const char *home = getenv("XDG_STATE_HOME");
	char folder[PATH_MAX];
	int side;

	if (home && home[0] == '/')
		snprintf(folder, sizeof(folder), "%s/oranger", home);
	else
		snprintf(folder, sizeof(folder), "%s/.local/state/oranger", getenv("HOME"));
	for (side = TrayLeft; side <= TrayRight; side++)
		snprintf(lists[side].path, sizeof(lists[side].path), "%s/tray-%s.conf", folder, sidenames[side]);
	makeparents(lists[TrayLeft].path);

	stepsource = wl_event_loop_add_timer(event_loop, step, NULL);
	watchdescriptor = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (watchdescriptor >= 0 && inotify_add_watch(watchdescriptor, folder, IN_CLOSE_WRITE | IN_MOVED_TO) >= 0)
		watchsource = wl_event_loop_add_fd(event_loop, watchdescriptor, WL_EVENT_READABLE, changed, NULL);
	else
		fprintf(stderr, "oranger: cannot watch %s, so its tray files are read only at start\n", folder);
	for (side = TrayLeft; side <= TrayRight; side++)
		readitems(side);
}

void
closeitems(void)
{
	int side;
	if (watchsource)
		wl_event_source_remove(watchsource);
	if (watchdescriptor >= 0)
		close(watchdescriptor);
	if (stepsource)
		wl_event_source_remove(stepsource);
	for (side = TrayLeft; side <= TrayRight; side++) {
		freeitems(&lists[side]);
		free(lists[side].written);
	}
}

/* each item where the push left it, kept inside the tray */
void
drawitems(Monitor *monitor, int side, PixelBuffer *buffer)
{
	ItemList *list = &lists[side];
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
