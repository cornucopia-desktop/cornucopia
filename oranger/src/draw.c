/* See LICENSE file for copyright and license details. */
#include <drm_fourcc.h>
#include <wlr/interfaces/wlr_buffer.h>
#include "oranger.h"

/* Pixels oranger draws itself, for the tab row and the trays. Colors are base16's RGBA. */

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

typedef enum { IconByApp, IconByPath, IconByName } IconKind;

typedef struct {
	IconKind kind;
	char *name;
	int32_t size;
	int found;
	raster_image image;
} CachedIcon;

static CachedIcon **icons; /* each its own, so an image stays where it is until forgeticons */
static size_t iconcount, iconcapacity;

static int
findicon(IconKind kind, const char *name, int32_t size, raster_image *image)
{
	switch (kind) {
	case IconByApp:
		return raster_icon_by_app(name, size, image) || raster_icon_by_name("application-x-executable", size, image);
	case IconByPath:
		return raster_icon_by_path(name, size, image) || raster_icon_by_name("text-x-generic", size, image);
	case IconByName:
		return raster_icon_by_name(name, size, image);
	}
	return 0;
}

static const raster_image *
cachedicon(IconKind kind, const char *name, int32_t size)
{
	CachedIcon *icon, **grown;
	size_t index, capacity;

	for (index = 0; index < iconcount; index++) {
		icon = icons[index];
		if (icon->kind == kind && icon->size == size && !strcmp(icon->name, name))
			return icon->found ? &icon->image : NULL;
	}
	if (iconcount == iconcapacity) {
		capacity = iconcapacity ? 2 * iconcapacity : 64;
		if (!(grown = realloc(icons, capacity * sizeof(*icons))))
			return NULL;
		icons = grown;
		iconcapacity = capacity;
	}
	if (!(icon = calloc(1, sizeof(*icon))) || !(icon->name = strdup(name))) {
		free(icon);
		return NULL;
	}
	icon->kind = kind;
	icon->size = size;
	icons[iconcount++] = icon;
	icon->found = findicon(kind, name, size, &icon->image);
	return icon->found ? &icon->image : NULL;
}

const raster_image *
appicon(const char *appid, int32_t size)
{
	return cachedicon(IconByApp, appid, size);
}

const raster_image *
pathicon(const char *path, int32_t size)
{
	return cachedicon(IconByPath, path, size);
}

const raster_image *
namedicon(const char *name, int32_t size)
{
	return cachedicon(IconByName, name, size);
}

/* after a reload: the icon theme may have changed */
void
forgeticons(void)
{
	size_t index;
	for (index = 0; index < iconcount; index++) {
		free(icons[index]->name);
		if (icons[index]->found)
			raster_free(&icons[index]->image);
		free(icons[index]);
	}
	free(icons);
	icons = NULL;
	iconcount = iconcapacity = 0;
}

/* the monitor's font at its scale, for the tab row and the trays */
void
loadfont(Monitor *monitor)
{
	uint32_t scale = (uint32_t)(monitor->wlr_output->scale * 120 + 0.5f);
	if (monitor->fontloaded && font_matches(&monitor->font, &fontsource, cellheight, scale))
		return;
	if (monitor->fontloaded)
		font_close(&monitor->font);
	monitor->font = (Font){0};
	if (!(monitor->fontloaded = font_load(&monitor->font, &fontsource, cellheight, scale)))
		fprintf(stderr, "oranger: the tab row's font: %s, so the tab row and the trays have no text\n", monitor->font.problem);
}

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

/* the box's pixels, layout units times scale */
PixelBuffer *
createpixels(struct wlr_box box, float scale)
{
	PixelBuffer *buffer = ecalloc(1, sizeof(*buffer));
	buffer->width = (int)((float)box.width * scale + 0.5f);
	buffer->height = (int)((float)box.height * scale + 0.5f);
	buffer->pixels = ecalloc((size_t)buffer->width * (size_t)buffer->height, sizeof(*buffer->pixels));
	wlr_buffer_init(&buffer->base, &pixelbufferimpl, buffer->width, buffer->height);
	return buffer;
}

/* the image alone, see-through where it is: ARGB premultiplied, as wlroots reads it */
PixelBuffer *
imagepixels(const raster_image *image)
{
	PixelBuffer *buffer = createpixels((struct wlr_box){ .width = image->width, .height = image->height }, 1);
	uint32_t rgba, alpha;
	int index;

	for (index = 0; index < image->width * image->height; index++) {
		rgba = image->pixels[index]; /* R, G, B, A bytes */
		alpha = rgba >> 24;
		buffer->pixels[index] = alpha << 24 | ((rgba & 0xff) * alpha / 255) << 16
				| ((rgba >> 8 & 0xff) * alpha / 255) << 8 | (rgba >> 16 & 0xff) * alpha / 255;
	}
	return buffer;
}

/* the node takes the buffer; the caller's reference is dropped */
void
showpixels(struct wlr_scene_buffer *node, PixelBuffer *buffer, struct wlr_box box)
{
	wlr_scene_buffer_set_buffer(node, &buffer->base);
	wlr_scene_buffer_set_dest_size(node, box.width, box.height);
	wlr_scene_node_set_position(&node->node, box.x, box.y);
	wlr_buffer_drop(&buffer->base);
}

void
fill(PixelBuffer *buffer, struct wlr_box box, uint32_t rgba)
{
	uint32_t color = argb(rgba);
	int x, y;
	for (y = MAX(0, box.y); y < MIN(buffer->height, box.y + box.height); y++) {
		for (x = MAX(0, box.x); x < MIN(buffer->width, box.x + box.width); x++)
			buffer->pixels[y * buffer->width + x] = color;
	}
}

/* libshapes' box, as sc2 apps draw their buttons; its cut corners keep what is under them */
void
fillbox(PixelBuffer *buffer, struct wlr_box box, shapes_box look)
{
	int line = shapes_line(buffer->height), x, y;
	uint32_t color;
	for (y = MAX(0, box.y); y < MIN(buffer->height, box.y + box.height); y++) {
		for (x = MAX(0, box.x); x < MIN(buffer->width, box.x + box.width); x++) {
			if (shapes_box_pixel(look, box.width, box.height, line, x - box.x, y - box.y, &color))
				buffer->pixels[y * buffer->width + x] = argb(color);
		}
	}
}

void
drawglyph(PixelBuffer *buffer, const Font *font, int left, int top, uint32_t codepoint, uint32_t rgba)
{
	uint8_t coverage[font->cell_width * font->cell_height];
	uint32_t color = argb(rgba), *pixel;
	int x, y;

	memset(coverage, 0, sizeof(coverage));
	font_draw(font, codepoint & GLYPH_CODEPOINT_MASK, coverage);
	for (y = MAX(0, -top); y < (int)font->cell_height && top + y < buffer->height; y++) {
		for (x = MAX(0, -left); x < (int)font->cell_width && left + x < buffer->width; x++) {
			pixel = &buffer->pixels[(top + y) * buffer->width + left + x];
			*pixel = blend(*pixel, color, coverage[y * font->cell_width + x]);
		}
	}
}

void
drawimage(PixelBuffer *buffer, const raster_image *image, int left, int top)
{
	uint32_t rgba, *pixel;
	int x, y;

	for (y = MAX(0, -top); y < image->height && top + y < buffer->height; y++) {
		for (x = MAX(0, -left); x < image->width && left + x < buffer->width; x++) {
			rgba = image->pixels[y * image->width + x];   /* R, G, B, A bytes */
			pixel = &buffer->pixels[(top + y) * buffer->width + left + x];
			*pixel = blend(*pixel, 0xff000000 | (rgba & 0xff) << 16 | (rgba & 0xff00) | (rgba >> 16 & 0xff),
					rgba >> 24);
		}
	}
}

/* UTF-8 read loosely: a broken sequence is what it decodes to. Returns the count, up to limit. */
static int
decode(const char *text, uint32_t *codepoints, int limit)
{
	const unsigned char *at = (const unsigned char *)text;
	int count = 0, extra;

	while (*at && count < limit) {
		extra = *at >= 0xf0 ? 3 : *at >= 0xe0 ? 2 : *at >= 0xc0 ? 1 : 0;
		codepoints[count] = *at++ & (0x7f >> extra);
		for (; extra > 0 && (*at & 0xc0) == 0x80; extra--)
			codepoints[count] = codepoints[count] << 6 | (*at++ & 0x3f);
		count++;
	}
	return count;
}

/* in cells */
int
labellength(const char *label)
{
	uint32_t codepoints[512];
	return decode(label, codepoints, (int)LENGTH(codepoints));
}

/* the label in columns cells from left, cut with … at its start to fit */
void
drawlabel(PixelBuffer *buffer, const Font *font, const char *label, int left, int top, int columns, uint32_t rgba)
{
	uint32_t codepoints[512];
	int count, first, index;

	if (columns <= 0)
		return;
	count = decode(label, codepoints, (int)LENGTH(codepoints));
	first = 0;
	if (count > columns) {
		drawglyph(buffer, font, left, top, 0x2026, rgba);
		left += (int)font->cell_width;
		first = count - (columns - 1);
	}
	for (index = first; index < count; index++, left += (int)font->cell_width)
		drawglyph(buffer, font, left, top, codepoints[index], rgba);
}
