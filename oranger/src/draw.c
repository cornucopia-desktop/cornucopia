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

#define ICONLIMIT 256 /* past it, the icons not drawn for ICONSECONDS leave */
#define ICONSECONDS 60

typedef enum { IconByApp, IconByPath, IconByName } IconKind;

typedef struct {
	Job job; /* an icon may be a thumbnail to make, so the worker finds it */
	IconKind kind;
	char *name;
	int32_t size;
	enum { IconSought, IconForgotten, IconReady } state; /* found and image are the worker's until IconReady */
	int found;
	raster_image image;
	time_t used;
} CachedIcon;

typedef struct {
	Job job;
	char name[];
} ThemeChange;

static CachedIcon **icons; /* each its own, so an image stays where it is until it leaves */
static size_t iconcount;

static void
findicon(Job *job)
{
	CachedIcon *icon = wl_container_of(job, icon, job);
	const char *name = icon->name;
	int32_t size = icon->size;
	raster_image *image = &icon->image;

	switch (icon->kind) {
	case IconByApp:
		icon->found = raster_icon_by_app(name, size, image)
				|| raster_icon_by_name("application-x-executable", size, image);
		break;
	case IconByPath:
		icon->found = raster_icon_by_path(name, size, image) || raster_icon_by_name("text-x-generic", size, image);
		break;
	case IconByName:
		icon->found = raster_icon_by_name(name, size, image);
		break;
	}
}

static void
freeicon(CachedIcon *icon)
{
	if (icon->found)
		raster_free(&icon->image);
	free(icon->name);
	free(icon);
}

/* one the worker is at is freed when handed back */
static void
forgeticon(CachedIcon *icon)
{
	if (icon->state == IconSought && !canceljob(&icon->job))
		icon->state = IconForgotten;
	else
		freeicon(icon);
}

static void
iconfound(Job *job)
{
	CachedIcon *icon = wl_container_of(job, icon, job);

	if (icon->state == IconForgotten) {
		freeicon(icon);
		return;
	}
	icon->state = IconReady;
	if (!icon->found)
		return;
	if (icon->kind == IconByApp) {
		drawtabrows();
	} else {
		staletray(TrayLeft);
		staletray(TrayRight);
	}
}

static void
forgetunused(time_t now)
{
	size_t index, kept = 0;

	for (index = 0; index < iconcount; index++) {
		if (now - icons[index]->used > ICONSECONDS)
			forgeticon(icons[index]);
		else
			icons[kept++] = icons[index];
	}
	iconcount = kept;
}

/* NULL while it is sought; what asks is drawn again once it is found */
static const raster_image *
cachedicon(IconKind kind, const char *name, int32_t size)
{
	CachedIcon *icon;
	struct timespec now;
	size_t index;

	clock_gettime(CLOCK_MONOTONIC, &now);
	for (index = 0; index < iconcount; index++) {
		icon = icons[index];
		if (icon->kind == kind && icon->size == size && !strcmp(icon->name, name)) {
			icon->used = now.tv_sec;
			return icon->state == IconReady && icon->found ? &icon->image : NULL;
		}
	}
	if (iconcount >= ICONLIMIT)
		forgetunused(now.tv_sec);
	icon = ecalloc(1, sizeof(*icon));
	if (!(icon->name = strdup(name))) {
		free(icon);
		return NULL;
	}
	icon->job.work = findicon;
	icon->job.done = iconfound;
	icon->kind = kind;
	icon->size = size;
	icon->used = now.tv_sec;
	icons = erealloc(icons, (iconcount + 1) * sizeof(*icons));
	icons[iconcount++] = icon;
	queuejob(&icon->job);
	return NULL;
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

static void
changetheme(Job *job)
{
	ThemeChange *change = wl_container_of(job, change, job);
	raster_icon_theme(change->name);
}

static void
themechanged(Job *job)
{
	ThemeChange *change = wl_container_of(job, change, job);
	free(change);
}

/* libraster looks icons up on one thread at a time, so the worker changes their theme too */
void
seticontheme(const char *name)
{
	size_t size = name ? strlen(name) + 1 : 1;
	ThemeChange *change = ecalloc(1, sizeof(*change) + size);

	if (name)
		memcpy(change->name, name, size);
	change->job.work = changetheme;
	change->job.done = themechanged;
	queuejob(&change->job);
}

/* after a reload: the icon theme may have changed */
void
forgeticons(void)
{
	size_t index;
	for (index = 0; index < iconcount; index++)
		forgeticon(icons[index]);
	free(icons);
	icons = NULL;
	iconcount = 0;
}

/* The colors, the fonts or the renderer changed: each tab row and tray is drawn again, and a font
 * that did not load is tried again. */
void
forgetdrawn(void)
{
	Monitor *monitor;

	wl_list_for_each(monitor, &monitors, link) {
		monitor->tabrowhash = 0;
		if (!monitor->fontloaded)
			monitor->font = (Font){0};
	}
	staletray(TrayLeft);
	staletray(TrayRight);
}

/* The monitor's font at its scale, for the tab row and the trays. One that does not load is not
 * tried again until something it was asked with changes. */
void
loadfont(Monitor *monitor)
{
	uint32_t scale = (uint32_t)(monitor->wlr_output->scale * 120 + 0.5f);
	if (font_matches(&monitor->font, &fontsource, cellheight, scale))
		return;
	closefont(monitor);
	monitor->font = (Font){0};
	if (!(monitor->fontloaded = font_load(&monitor->font, &fontsource, cellheight, scale))) {
		fprintf(stderr, "oranger: the tab row's font: %s, so the tab row and the trays have no text\n", monitor->font.problem);
		font_close(&monitor->font);
	}
}

void
closefont(Monitor *monitor)
{
	size_t index;

	for (index = 0; index < LENGTH(monitor->glyphs); index++) {
		free(monitor->glyphs[index].coverage);
		monitor->glyphs[index].coverage = NULL;
	}
	if (monitor->fontloaded)
		font_close(&monitor->font);
	monitor->fontloaded = 0;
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

	if (!alpha)
		return under;
	if (alpha == 255)
		return 0xff000000 | over;
	for (shift = 0; shift < 24; shift += 8) {
		channel = (((over >> shift) & 0xff) * alpha + ((under >> shift) & 0xff) * (255 - alpha)) / 255;
		result |= channel << shift;
	}
	return result;
}

/* layout units in pixels */
int
scaled(int length, float scale)
{
	return (int)((float)length * scale + 0.5f);
}

/* the box's pixels */
PixelBuffer *
createpixels(struct wlr_box box, float scale)
{
	PixelBuffer *buffer = ecalloc(1, sizeof(*buffer));
	buffer->width = scaled(box.width, scale);
	buffer->height = scaled(box.height, scale);
	buffer->pixels = ecalloc((size_t)buffer->width * (size_t)buffer->height, sizeof(*buffer->pixels));
	wlr_buffer_init(&buffer->base, &pixelbufferimpl, buffer->width, buffer->height);
	return buffer;
}

/* R, G, B, A bytes as ARGB premultiplied, as wlroots reads it */
uint32_t
premultiplied(uint32_t rgba)
{
	uint32_t alpha = rgba >> 24;
	return alpha << 24 | ((rgba & 0xff) * alpha / 255) << 16 | ((rgba >> 8 & 0xff) * alpha / 255) << 8
			| (rgba >> 16 & 0xff) * alpha / 255;
}

/* the image alone, see-through where it is */
PixelBuffer *
imagepixels(const raster_image *image)
{
	PixelBuffer *buffer = createpixels((struct wlr_box){ .width = image->width, .height = image->height }, 1);
	int index;

	for (index = 0; index < image->width * image->height; index++)
		buffer->pixels[index] = premultiplied(image->pixels[index]);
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

Pane
createpane(struct wlr_scene_tree *parent)
{
	Pane pane = { .tree = wlr_scene_tree_create(parent) };
	pane.color = wlr_scene_rect_create(pane.tree, 0, 0, (float[4]){ 0 });
	pane.pixels = wlr_scene_buffer_create(pane.tree, NULL);
	return pane;
}

void
clearpane(Pane *pane)
{
	wlr_scene_rect_set_size(pane->color, 0, 0);
	wlr_scene_buffer_set_buffer(pane->pixels, NULL);
}

/* one color over the box, with no buffer to fill and upload */
void
showpanecolor(Pane *pane, struct wlr_box box, uint32_t rgba, float opacity)
{
	float color[4];
	int channel;

	setcolor(color, rgba);
	for (channel = 0; channel < 4; channel++)
		color[channel] *= opacity;
	wlr_scene_buffer_set_buffer(pane->pixels, NULL);
	wlr_scene_node_set_position(&pane->tree->node, box.x, box.y);
	wlr_scene_rect_set_color(pane->color, color);
	wlr_scene_rect_set_size(pane->color, box.width, box.height);
}

void
showpanepixels(Pane *pane, PixelBuffer *buffer, struct wlr_box box)
{
	wlr_scene_rect_set_size(pane->color, 0, 0);
	wlr_scene_node_set_position(&pane->tree->node, box.x, box.y);
	showpixels(pane->pixels, buffer, (struct wlr_box){ 0, 0, box.width, box.height });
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

/* the glyph's cell of coverage, kept until another takes its slot or the font closes */
static const uint8_t *
glyphcoverage(Monitor *monitor, uint32_t codepoint)
{
	Glyph *glyph = &monitor->glyphs[codepoint % LENGTH(monitor->glyphs)];
	size_t size = (size_t)monitor->font.cell_width * monitor->font.cell_height;

	if (glyph->coverage && glyph->codepoint == codepoint)
		return glyph->coverage;
	if (glyph->coverage)
		memset(glyph->coverage, 0, size);
	else
		glyph->coverage = ecalloc(size, 1);
	glyph->codepoint = codepoint;
	font_draw(&monitor->font, codepoint, glyph->coverage);
	return glyph->coverage;
}

static void
drawglyph(PixelBuffer *buffer, Monitor *monitor, int left, int top, uint32_t codepoint, uint32_t rgba)
{
	const Font *font = &monitor->font;
	const uint8_t *coverage = glyphcoverage(monitor, codepoint & GLYPH_CODEPOINT_MASK);
	uint32_t color = argb(rgba), *pixel;
	int x, y;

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
drawlabel(PixelBuffer *buffer, Monitor *monitor, const char *label, int left, int top, int columns, uint32_t rgba)
{
	uint32_t codepoints[512];
	int count, first, index, cellwidth = (int)monitor->font.cell_width;

	if (columns <= 0)
		return;
	count = decode(label, codepoints, (int)LENGTH(codepoints));
	first = 0;
	if (count > columns) {
		drawglyph(buffer, monitor, left, top, 0x2026, rgba);
		left += cellwidth;
		first = count - (columns - 1);
	}
	for (index = first; index < count; index++, left += cellwidth)
		drawglyph(buffer, monitor, left, top, codepoints[index], rgba);
}
