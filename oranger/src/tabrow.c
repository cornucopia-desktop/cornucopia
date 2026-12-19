/* See LICENSE file for copyright and license details. */
#include "oranger.h"

/* Each monitor's tab row: one sc2 cell tall, the tabs sharing its columns. A tab is a blank
 * column, the icon over two (a cell is 1:2), a blank, the title cut with … at its start, a blank. */

#define ICONCOLUMNS 6 /* a narrower tab has no icon */

/* FNV-1a */
static uint64_t
hashed(uint64_t hash, const void *data, size_t length)
{
	const unsigned char *byte;
	for (byte = data; byte < (const unsigned char *)data + length; byte++)
		hash = (hash ^ *byte) * 0x100000001b3;
	return hash;
}

static int
tabcount(Monitor *monitor)
{
	Client *client;
	int count = 0;
	wl_list_for_each(client, &clients, link)
		count += istab(client, monitor);
	return count;
}

/* tab index's first column and the next tab's, out of columns */
static void
tabspan(int index, int count, int columns, int *start, int *end)
{
	*start = index * columns / count;
	*end = (index + 1) * columns / count;
}

/* with no font, half the row's height: a cell is 1:2 */
static int
cellwidthof(Monitor *monitor)
{
	int height = scaled(monitor->tabrow.height, monitor->wlr_output->scale);
	return MAX(1, monitor->fontloaded ? (int)monitor->font.cell_width : height / 2);
}

/* selected: the monitor's, whether or not the monitor has the focus */
static void
tabcolors(Client *client, Client *selected, uint32_t *background, uint32_t *text)
{
	*background = scheme[0x1];
	*text = scheme[0x5];
	if (client == selected && client->monitor == selectedmonitor) {
		*background = scheme[0xD];
		*text = scheme[0x0];
	} else if (client == selected) {
		*background = scheme[0x2];
	} else if (client->isurgent) {
		*background = scheme[0x8];
		*text = scheme[0x0];
	}
}

/* of all a row is drawn from, so one that would look the same is not drawn again */
static uint64_t
tabrowhash(Monitor *monitor, Client *selected, int count, int columns, int height)
{
	uint64_t hash = 0xcbf29ce484222325;
	const raster_image *icon;
	const char *title;
	uint32_t colors[2];
	Client *client;
	int index = 0, start, end;

	hash = hashed(hash, &monitor->tabrow, sizeof(monitor->tabrow));
	hash = hashed(hash, &monitor->wlr_output->scale, sizeof(monitor->wlr_output->scale));
	wl_list_for_each(client, &clients, link) {
		if (!istab(client, monitor))
			continue;
		tabspan(index++, count, columns, &start, &end);
		tabcolors(client, selected, &colors[0], &colors[1]);
		icon = end - start >= ICONCOLUMNS ? appicon(client_get_appid(client), height) : NULL;
		title = client_get_title(client);
		hash = hashed(hash, colors, sizeof(colors));
		hash = hashed(hash, &icon, sizeof(icon));
		hash = hashed(hash, title, strlen(title) + 1);
	}
	return hash;
}

void
drawtabrow(Monitor *monitor)
{
	Client *client, *selected = focustop(monitor) ? rootof(focustop(monitor)) : NULL;
	const raster_image *icon;
	PixelBuffer *buffer;
	uint32_t background, text;
	uint64_t hash;
	int count, width, height, columns, index = 0, start, end, column, cellwidth;

	if (!monitor->tabrowbuffer || !monitor->tabrow.width || !monitor->tabrow.height)
		return;
	if (!(count = tabcount(monitor))) {
		wlr_scene_buffer_set_buffer(monitor->tabrowbuffer, NULL);
		monitor->tabrowhash = 0;
		return;
	}
	loadfont(monitor);
	width = scaled(monitor->tabrow.width, monitor->wlr_output->scale);
	height = scaled(monitor->tabrow.height, monitor->wlr_output->scale);
	cellwidth = cellwidthof(monitor);
	columns = width / cellwidth;
	if ((hash = tabrowhash(monitor, selected, count, columns, height)) == monitor->tabrowhash)
		return;
	monitor->tabrowhash = hash;
	buffer = createpixels(monitor->tabrow, monitor->wlr_output->scale);
	fill(buffer, (struct wlr_box){ 0, 0, width, height }, scheme[0x1]);

	wl_list_for_each(client, &clients, link) {
		if (!istab(client, monitor))
			continue;
		tabspan(index++, count, columns, &start, &end);
		tabcolors(client, selected, &background, &text);
		/* the last box takes the pixels short of a whole cell, so the row ends at the edge; text stays on cells */
		fillbox(buffer, (struct wlr_box){ start * cellwidth, 0,
				(end == columns ? width : end * cellwidth) - start * cellwidth, height },
				shapes_button(background, text));
		column = start + 1;
		if (end - start >= ICONCOLUMNS) {
			/* centered in a square of the row's height */
			if ((icon = appicon(client_get_appid(client), height)))
				drawimage(buffer, icon, column * cellwidth + (height - icon->width) / 2, (height - icon->height) / 2);
			column += 3;
		}
		if (monitor->fontloaded)
			drawlabel(buffer, monitor, client_get_title(client), column * cellwidth, 0, end - 1 - column,
					text);
	}

	showpixels(monitor->tabrowbuffer, buffer, monitor->tabrow);
}

void
drawtabrows(void)
{
	Monitor *monitor;
	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled)
			drawtabrow(monitor);
	}
}

/* the tab under a layout x on the monitor's row */
Client *
tabunder(Monitor *monitor, double x)
{
	Client *client;
	int count = tabcount(monitor), cellwidth, columns, column, index = 0, start, end;
	float scale = monitor->wlr_output->scale;

	if (!count)
		return NULL;
	cellwidth = cellwidthof(monitor);
	columns = scaled(monitor->tabrow.width, scale) / cellwidth;
	column = (int)((x - monitor->tabrow.x) * scale) / cellwidth;
	wl_list_for_each(client, &clients, link) {
		if (!istab(client, monitor))
			continue;
		tabspan(index++, count, columns, &start, &end);
		if (column < end)
			return client;
	}
	return NULL;
}
