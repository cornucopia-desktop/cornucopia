/* See LICENSE file for copyright and license details. */
#include "oranger.h"

/* Each monitor's tab row: one sc2 cell tall, the tabs sharing its columns. A tab is a blank
 * column, the icon over two (a cell is 1:2), a blank, the title cut with … at its start, a blank. */

/* the icon, centered in a square of the row's height */
static void
drawicon(PixelBuffer *buffer, const char *appid, int left)
{
	const raster_image *image = appicon(appid, buffer->height);
	if (image)
		drawimage(buffer, image, left + (buffer->height - image->width) / 2, (buffer->height - image->height) / 2);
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
	int height = (int)((float)monitor->tabrow.height * monitor->wlr_output->scale + 0.5f);
	return MAX(1, monitor->fontloaded ? (int)monitor->font.cell_width : height / 2);
}

void
drawtabrow(Monitor *monitor)
{
	Client *client, *selected = focustop(monitor) ? rootof(focustop(monitor)) : NULL;
	PixelBuffer *buffer;
	uint32_t background, text;
	int count, columns, index = 0, start, end, column, cellwidth;

	if (!monitor->tabrowbuffer || !monitor->tabrow.width || !monitor->tabrow.height)
		return;
	if (!(count = tabcount(monitor))) {
		wlr_scene_buffer_set_buffer(monitor->tabrowbuffer, NULL);
		return;
	}
	loadfont(monitor);
	buffer = createpixels(monitor->tabrow, monitor->wlr_output->scale);
	fill(buffer, (struct wlr_box){ 0, 0, buffer->width, buffer->height }, scheme[0x1]);

	cellwidth = cellwidthof(monitor);
	columns = buffer->width / cellwidth;
	wl_list_for_each(client, &clients, link) {
		if (!istab(client, monitor))
			continue;
		tabspan(index++, count, columns, &start, &end);
		background = scheme[0x1];
		text = scheme[0x5];
		if (client == selected && monitor == selectedmonitor) {
			background = scheme[0xD];
			text = scheme[0x0];
		} else if (client == selected) {
			background = scheme[0x2];
		} else if (client->isurgent) {
			background = scheme[0x8];
			text = scheme[0x0];
		}
		/* the last box takes the pixels short of a whole cell, so the row ends at the edge; text stays on cells */
		fillbox(buffer, (struct wlr_box){ start * cellwidth, 0,
				(end == columns ? buffer->width : end * cellwidth) - start * cellwidth, buffer->height },
				shapes_button(background, text));
		column = start + 1;
		if (end - start >= 6) {
			drawicon(buffer, client_get_appid(client), column * cellwidth);
			column += 3;
		}
		if (monitor->fontloaded)
			drawlabel(buffer, &monitor->font, client_get_title(client), column * cellwidth, 0, end - 1 - column,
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
	columns = (int)((float)monitor->tabrow.width * scale + 0.5f) / cellwidth;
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
