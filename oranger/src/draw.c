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
drawimage(PixelBuffer *buffer, const icons_image *image, int left, int top)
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

/* The label in columns cells from left, cut with … at its start to fit. UTF-8 is read loosely:
 * a broken sequence draws as what it decodes to. */
void
drawlabel(PixelBuffer *buffer, const Font *font, const char *label, int left, int top, int columns, uint32_t rgba)
{
	uint32_t codepoints[512];
	const unsigned char *at = (const unsigned char *)label;
	int count = 0, first, index, extra;

	if (columns <= 0)
		return;
	while (*at && count < (int)LENGTH(codepoints)) {
		extra = *at >= 0xf0 ? 3 : *at >= 0xe0 ? 2 : *at >= 0xc0 ? 1 : 0;
		codepoints[count] = *at++ & (0x7f >> extra);
		for (; extra > 0 && (*at & 0xc0) == 0x80; extra--)
			codepoints[count] = codepoints[count] << 6 | (*at++ & 0x3f);
		count++;
	}
	first = 0;
	if (count > columns) {
		drawglyph(buffer, font, left, top, 0x2026, rgba);
		left += (int)font->cell_width;
		first = count - (columns - 1);
	}
	for (index = first; index < count; index++, left += (int)font->cell_width)
		drawglyph(buffer, font, left, top, codepoints[index], rgba);
}
