/* See LICENSE file for copyright and license details. */
#include <drm_fourcc.h>
#include <wlr/interfaces/wlr_buffer.h>
#include "oranger.h"
#include "icons.h"

/* Each monitor's tab row: one sc2 cell tall, the tabs sharing its columns. A tab is a blank
 * column, the icon over two (a cell is 1:2), a blank, the title cut with … at its start, a blank. */

typedef struct {
	struct wlr_buffer base;
	uint32_t *pixels; /* ARGB8888 */
	int width, height;
} PixelBuffer;

typedef struct {
	char *appid;
	int32_t size;
	int found;
	icons_image image;
} CachedIcon;

static CachedIcon *icons;
static size_t iconcount;

static void
destroypixels(struct wlr_buffer *buffer)
{
	PixelBuffer *pixels = wl_container_of(buffer, pixels, base);
	wlr_buffer_finish(buffer);
	free(pixels->pixels);
	free(pixels);
}

static bool
beginpixelaccess(struct wlr_buffer *buffer, uint32_t flags, void **data, uint32_t *format, size_t *stride)
{
	PixelBuffer *pixels = wl_container_of(buffer, pixels, base);
	*data = pixels->pixels;
	*format = DRM_FORMAT_ARGB8888;
	*stride = (size_t)pixels->width * 4;
	return true;
}

static void
endpixelaccess(struct wlr_buffer *buffer)
{
}

static const struct wlr_buffer_impl pixelbufferimpl = {
	.destroy = destroypixels,
	.begin_data_ptr_access = beginpixelaccess,
	.end_data_ptr_access = endpixelaccess,
};

/* base16's RGBA as ARGB */
static uint32_t
argb(uint32_t rgba)
{
	return rgba >> 8 | (rgba & 0xff) << 24;
}

static uint32_t
blend(uint32_t under, uint32_t over, uint32_t alpha)
{
	uint32_t result = 0xff000000, shift, channel;
	for (shift = 0; shift < 24; shift += 8) {
		channel = (((over >> shift) & 0xff) * alpha + ((under >> shift) & 0xff) * (255 - alpha)) / 255;
		result |= channel << shift;
	}
	return result;
}

static void
fill(PixelBuffer *buffer, int left, int width, uint32_t color)
{
	int x, y;
	for (y = 0; y < buffer->height; y++) {
		for (x = MAX(0, left); x < MIN(buffer->width, left + width); x++)
			buffer->pixels[y * buffer->width + x] = color;
	}
}

static void
drawglyph(PixelBuffer *buffer, const Font *font, int left, uint32_t codepoint, uint32_t color)
{
	uint8_t coverage[font->cell_width * font->cell_height];
	uint32_t *pixel;
	int x, y;

	memset(coverage, 0, sizeof(coverage));
	font_draw(font, codepoint & GLYPH_CODEPOINT_MASK, coverage);
	for (y = 0; y < (int)font->cell_height && y < buffer->height; y++) {
		for (x = 0; x < (int)font->cell_width && left + x < buffer->width; x++) {
			pixel = &buffer->pixels[y * buffer->width + left + x];
			*pixel = blend(*pixel, color, coverage[y * font->cell_width + x]);
		}
	}
}

static const icons_image *
iconof(const char *appid, int32_t size)
{
	CachedIcon *icon;
	for (icon = icons; icon < icons + iconcount; icon++) {
		if (icon->size == size && !strcmp(icon->appid, appid))
			return icon->found ? &icon->image : NULL;
	}
	icons = erealloc(icons, (iconcount + 1) * sizeof(*icons));
	icon = &icons[iconcount++];
	*icon = (CachedIcon){ .appid = strdup(appid), .size = size };
	icon->found = icons_by_app(appid, size, &icon->image)
			|| icons_by_name("application-x-executable", size, &icon->image);
	return icon->found ? &icon->image : NULL;
}

/* the icon, centered in a square of the row's height */
static void
drawicon(PixelBuffer *buffer, const char *appid, int left)
{
	const icons_image *image = iconof(appid, buffer->height);
	int x, y, top, inset;
	uint32_t rgba, *pixel;

	if (!image)
		return;
	inset = (buffer->height - image->width) / 2;
	top = (buffer->height - image->height) / 2;
	for (y = 0; y < image->height; y++) {
		for (x = 0; x < image->width && left + inset + x < buffer->width; x++) {
			rgba = image->pixels[y * image->width + x];   /* R, G, B, A bytes */
			pixel = &buffer->pixels[(top + y) * buffer->width + left + inset + x];
			*pixel = blend(*pixel, 0xff000000 | (rgba & 0xff) << 16 | (rgba & 0xff00) | (rgba >> 16 & 0xff),
					rgba >> 24);
		}
	}
}

/* The title from the column given, cut with … at its start to fit. UTF-8 is read loosely:
 * a broken sequence draws as what it decodes to. */
static void
drawtitle(PixelBuffer *buffer, const Font *font, const char *title, int column, int columns, uint32_t color)
{
	uint32_t codepoints[512];
	const unsigned char *at = (const unsigned char *)title;
	int count = 0, first, index, extra;

	while (*at && count < (int)LENGTH(codepoints)) {
		extra = *at >= 0xf0 ? 3 : *at >= 0xe0 ? 2 : *at >= 0xc0 ? 1 : 0;
		codepoints[count] = *at++ & (0x7f >> extra);
		for (; extra > 0 && (*at & 0xc0) == 0x80; extra--)
			codepoints[count] = codepoints[count] << 6 | (*at++ & 0x3f);
		count++;
	}
	if (columns <= 0)
		return;
	first = 0;
	if (count > columns) {
		drawglyph(buffer, font, column++ * (int)font->cell_width, 0x2026, color);
		first = count - (columns - 1);
	}
	for (index = first; index < count; index++)
		drawglyph(buffer, font, column++ * (int)font->cell_width, codepoints[index], color);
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

static void
loadfont(Monitor *monitor)
{
	uint32_t scale = (uint32_t)(monitor->wlr_output->scale * 120 + 0.5f);
	if (monitor->fontloaded && font_matches(&monitor->font, fontpath, cellheight, scale))
		return;
	if (monitor->fontloaded)
		font_close(&monitor->font);
	monitor->font = (Font){0};
	if (!(monitor->fontloaded = font_load(&monitor->font, fontpath, cellheight, scale)))
		fprintf(stderr, "oranger: %s: %s, so the tab row has no text\n", fontpath, monitor->font.problem);
}

void
drawtabrow(Monitor *monitor)
{
	Client *client, *selected = focustop(monitor) ? rootof(focustop(monitor)) : NULL;
	PixelBuffer *buffer;
	uint32_t background, text;
	int count, columns, index = 0, start, end, column, cellwidth;
	float scale = monitor->wlr_output->scale;

	if (!monitor->tabrowbuffer || !monitor->tabrow.width || !monitor->tabrow.height)
		return;
	loadfont(monitor);
	buffer = ecalloc(1, sizeof(*buffer));
	buffer->width = (int)((float)monitor->tabrow.width * scale + 0.5f);
	buffer->height = (int)((float)monitor->tabrow.height * scale + 0.5f);
	buffer->pixels = ecalloc((size_t)buffer->width * (size_t)buffer->height, sizeof(*buffer->pixels));
	wlr_buffer_init(&buffer->base, &pixelbufferimpl, buffer->width, buffer->height);
	fill(buffer, 0, buffer->width, argb(scheme[0x1]));

	count = tabcount(monitor);
	cellwidth = monitor->fontloaded ? (int)monitor->font.cell_width : buffer->height / 2;
	columns = buffer->width / MAX(1, cellwidth);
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
		fill(buffer, start * cellwidth, (end - start) * cellwidth, argb(background));
		column = start + 1;
		if (end - start >= 6) {
			drawicon(buffer, client_get_appid(client), column * cellwidth);
			column += 3;
		}
		if (monitor->fontloaded)
			drawtitle(buffer, &monitor->font, client_get_title(client), column, end - 1 - column, argb(text));
	}

	wlr_scene_buffer_set_buffer(monitor->tabrowbuffer, &buffer->base);
	wlr_scene_buffer_set_dest_size(monitor->tabrowbuffer, monitor->tabrow.width, monitor->tabrow.height);
	wlr_scene_node_set_position(&monitor->tabrowbuffer->node, monitor->tabrow.x, monitor->tabrow.y);
	wlr_buffer_drop(&buffer->base);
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
	cellwidth = monitor->fontloaded ? (int)monitor->font.cell_width
			: (int)((float)monitor->tabrow.height * scale + 0.5f) / 2;
	columns = (int)((float)monitor->tabrow.width * scale + 0.5f) / MAX(1, cellwidth);
	column = (int)((x - monitor->tabrow.x) * scale) / MAX(1, cellwidth);
	wl_list_for_each(client, &clients, link) {
		if (!istab(client, monitor))
			continue;
		tabspan(index++, count, columns, &start, &end);
		if (column < end)
			return client;
	}
	return NULL;
}

/* after a reload: the icon theme may have changed */
void
forgeticons(void)
{
	size_t index;
	for (index = 0; index < iconcount; index++) {
		free(icons[index].appid);
		if (icons[index].found)
			icons_free(&icons[index].image);
	}
	free(icons);
	icons = NULL;
	iconcount = 0;
}
