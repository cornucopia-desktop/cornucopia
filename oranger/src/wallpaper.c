/* See LICENSE file for copyright and license details. */
#include <dirent.h>
#include <sys/stat.h>
#include "oranger.h"
#include "forms.h"

/* Each monitor's (wallpaper ...) under the background layer. The worker reads an image, or lists the
 * ones a slideshow shows; a color needs neither. */

typedef struct {
	Job job;
	struct wl_list link;
	Monitor *monitor; /* NULL once the monitor is gone */
	unsigned long serial;
	WallpaperForm form;
	char path[4096]; /* the file, for an :image, :folder or :list */
	PixelBuffer *buffer; /* the monitor's size, made on the main thread, filled by the worker; NULL for a listing */
	int read; /* the file decoded */
	char **paths; /* a listing's */
	size_t pathcount;
} Task;

static struct wl_list tasks = { &tasks, &tasks }; /* Task.link; the main thread's alone */

EMBED(orangeslices, "assets/orange-slices-by-anastasiya-trefelova.png");
static const char *const builtins[][2] = { [BuiltinOrangeSlices] = { orangeslices, orangeslicesend } };

/* the region of the image, averaged into the box of the buffer: ARGB premultiplied */
static void
scaleinto(PixelBuffer *buffer, const raster_image *image, struct wlr_box region, struct wlr_box into)
{
	const uint8_t *pixel;
	uint64_t sums[4], count;
	const uint32_t *from;
	uint32_t *to;
	int row, column, top, bottom, left, right, sourcerow, sourcecolumn, channel;

	if (region.width == into.width && region.height == into.height) {
		for (row = 0; row < into.height; row++) {
			from = &image->pixels[(size_t)(region.y + row) * image->width + region.x];
			to = &buffer->pixels[(size_t)(into.y + row) * buffer->width + into.x];
			for (column = 0; column < into.width; column++)
				to[column] = premultiplied(from[column]);
		}
		return;
	}
	for (row = 0; row < into.height; row++) {
		top = region.y + (int)((long)row * region.height / into.height);
		bottom = MAX(top + 1, region.y + (int)((long)(row + 1) * region.height / into.height));
		for (column = 0; column < into.width; column++) {
			left = region.x + (int)((long)column * region.width / into.width);
			right = MAX(left + 1, region.x + (int)((long)(column + 1) * region.width / into.width));
			memset(sums, 0, sizeof(sums));
			for (sourcerow = top; sourcerow < bottom; sourcerow++) {
				for (sourcecolumn = left; sourcecolumn < right; sourcecolumn++) {
					pixel = (const uint8_t *)&image->pixels[(size_t)sourcerow * image->width + sourcecolumn];
					for (channel = 0; channel < 3; channel++)
						sums[channel] += (uint64_t)pixel[channel] * pixel[3];
					sums[3] += pixel[3];
				}
			}
			count = (uint64_t)(bottom - top) * (uint64_t)(right - left);
			buffer->pixels[(size_t)(into.y + row) * buffer->width + into.x + column] = (uint32_t)(sums[3] / count) << 24
					| (uint32_t)(sums[0] / 255 / count) << 16 | (uint32_t)(sums[1] / 255 / count) << 8
					| (uint32_t)(sums[2] / 255 / count);
		}
	}
}

/* the image into the buffer by :fit; what it leaves uncovered stays clear */
static void
compose(PixelBuffer *buffer, const raster_image *image, int fit)
{
	int width = buffer->width, height = buffer->height, x, y;
	struct wlr_box whole = { 0, 0, image->width, image->height }, all = { 0, 0, width, height }, part;
	int wider = (long)image->width * height > (long)width * image->height;

	switch (fit) {
	case FitStretch:
		scaleinto(buffer, image, whole, all);
		break;
	case FitFill:
		part = whole;
		if (wider)
			part.width = MAX(1, (int)((long)width * image->height / height));
		else
			part.height = MAX(1, (int)((long)height * image->width / width));
		part.x = (image->width - part.width) / 2;
		part.y = (image->height - part.height) / 2;
		scaleinto(buffer, image, part, all);
		break;
	case FitFit:
		part = all;
		if (wider)
			part.height = MAX(1, (int)((long)image->height * width / image->width));
		else
			part.width = MAX(1, (int)((long)image->width * height / image->height));
		part.x = (width - part.width) / 2;
		part.y = (height - part.height) / 2;
		scaleinto(buffer, image, whole, part);
		break;
	case FitCenter:
		part = (struct wlr_box){ 0, 0, MIN(image->width, width), MIN(image->height, height) };
		scaleinto(buffer, image, (struct wlr_box){ (image->width - part.width) / 2, (image->height - part.height) / 2,
				part.width, part.height }, (struct wlr_box){ (width - part.width) / 2, (height - part.height) / 2,
				part.width, part.height });
		break;
	case FitTile:
		for (y = 0; y < height; y += image->height) {
			for (x = 0; x < width; x += image->width) {
				part = (struct wlr_box){ 0, 0, MIN(image->width, width - x), MIN(image->height, height - y) };
				scaleinto(buffer, image, part, (struct wlr_box){ x, y, part.width, part.height });
			}
		}
		break;
	}
}

/* the task's file, or the image built in */
static int
readimage(const Task *task, raster_image *image)
{
	const char *const *bytes = builtins[task->form.builtin];

	if (task->form.source != SourceBuiltin)
		return raster_image_by_file(task->path, image);
	return raster_image_by_memory((const unsigned char *)bytes[0], (size_t)(bytes[1] - bytes[0]), image);
}

static void
readtask(Job *job)
{
	Task *task = wl_container_of(job, task, job);
	raster_image image;

	if ((task->read = readimage(task, &image))) {
		/* (hole wallpaper-recolour :tags (oranger post-release-feature) :sev gap) an image of 16 colours or fewer is drawn as read; its colours should become the theme's base16 ones */
		compose(task->buffer, &image, task->form.fit);
		raster_free(&image);
	}
}

static void
freepaths(char **paths, size_t count)
{
	size_t index;
	for (index = 0; index < count; index++)
		free(paths[index]);
	free(paths);
}

/* the buffer, when there is one, has been shown or dropped */
static void
freetask(Task *task)
{
	wl_list_remove(&task->link);
	freepaths(task->paths, task->pathcount);
	free(task);
}

static void
droptask(Task *task)
{
	if (task->buffer)
		wlr_buffer_drop(&task->buffer->base);
	freetask(task);
}

/* the monitor's tasks the worker has not begun, dropped */
static void
dropqueued(Monitor *monitor)
{
	Task *task, *next;

	wl_list_for_each_safe(task, next, &tasks, link) {
		if (task->monitor == monitor && canceljob(&task->job))
			droptask(task);
	}
}

/* a task for the monitor's wallpaper, in place of any before it; the caller queues it */
static Task *
createtask(Monitor *monitor, void (*work)(Job *), void (*done)(Job *))
{
	Task *task = ecalloc(1, sizeof(*task));

	dropqueued(monitor);
	task->job.work = work;
	task->job.done = done;
	task->monitor = monitor;
	task->serial = ++monitor->wallpaper.serial;
	task->form = monitor->wallpaper.form;
	wl_list_insert(&tasks, &task->link);
	return task;
}

/* whether the wallpaper still waits for this task */
static int
wanted(const Task *task)
{
	return task->monitor && task->serial == task->monitor->wallpaper.serial;
}

int
slideshow(const WallpaperForm *form)
{
	return form->source == SourceFolder || form->source == SourceList;
}

static void
taskread(Job *job)
{
	Task *task = wl_container_of(job, task, job);
	Monitor *monitor = task->monitor;

	if (!wanted(task)) {
		droptask(task);
		return;
	}
	if (slideshow(&task->form))
		wl_event_source_timer_update(monitor->wallpaper.timer, task->form.seconds * 1000);
	if (!task->read) {
		fprintf(stderr, "oranger: cannot read the wallpaper %s\n",
				task->form.source == SourceBuiltin ? task->form.name : task->path);
		droptask(task);
		return;
	}
	showpanepixels(&monitor->wallpaper.pane, task->buffer, monitor->geometry);
	freetask(task);
}

/* the file or built-in image drawn at the monitor's size, in place of the one shown when done; a color at once */
static void
drawwallpaper(Monitor *monitor)
{
	Wallpaper *wallpaper = &monitor->wallpaper;
	Task *task;

	wallpaper->drawn = 1;
	wallpaper->width = scaled(monitor->geometry.width, monitor->wlr_output->scale);
	wallpaper->height = scaled(monitor->geometry.height, monitor->wlr_output->scale);
	if (wallpaper->form.source == SourceColor) {
		dropqueued(monitor);
		showpanecolor(&wallpaper->pane, monitor->geometry, wallpaper->form.color, 1);
		return;
	}
	task = createtask(monitor, readtask, taskread);
	snprintf(task->path, sizeof(task->path), "%s", wallpaper->path);
	task->buffer = createpixels(monitor->geometry, monitor->wlr_output->scale);
	queuejob(&task->job);
}

static void
drawfile(Monitor *monitor, const char *path)
{
	snprintf(monitor->wallpaper.path, sizeof(monitor->wallpaper.path), "%s", path);
	drawwallpaper(monitor);
}

static int
comparepaths(const void *first, const void *second)
{
	return strcmp(*(char *const *)first, *(char *const *)second);
}

static void
addpath(Task *task, const char *path)
{
	task->paths = erealloc(task->paths, (task->pathcount + 1) * sizeof(*task->paths));
	task->paths[task->pathcount++] = strdup(path);
}

static void
forgetpaths(Wallpaper *wallpaper)
{
	freepaths(wallpaper->paths, wallpaper->pathcount);
	wallpaper->paths = NULL;
	wallpaper->pathcount = wallpaper->position = 0;
}

/* the files in the :folder, by name */
static void
listfolder(Task *task)
{
	DIR *folder = opendir(task->form.path);
	struct dirent *entry;
	struct stat status;
	char path[8192];

	if (!folder) {
		fprintf(stderr, "oranger: cannot open the wallpaper folder %s\n", task->form.path);
		return;
	}
	while ((entry = readdir(folder))) {
		snprintf(path, sizeof(path), "%s/%s", task->form.path, entry->d_name);
		if (entry->d_name[0] != '.' && !stat(path, &status) && S_ISREG(status.st_mode))
			addpath(task, path);
	}
	closedir(folder);
	qsort(task->paths, task->pathcount, sizeof(*task->paths), comparepaths);
}

/* the :list file's paths, one a line, in its order */
static void
listfile(Task *task)
{
	char *text = piece_text_read(task->form.path, TEXTMAXIMUM), *line, *next, path[4096];

	if (!text) {
		fprintf(stderr, "oranger: cannot read the wallpaper list %s\n", task->form.path);
		return;
	}
	for (line = text; *line; line = next) {
		next = line + strcspn(line, "\n");
		if (*next)
			*next++ = '\0';
		if (!*line)
			continue;
		if (forms_path(line, path, sizeof(path)))
			addpath(task, path);
		else
			fprintf(stderr, "oranger: %s: %s is neither a full path nor one starting with ~/\n", task->form.path, line);
	}
	free(text);
}

static void
listpaths(Job *job)
{
	Task *task = wl_container_of(job, task, job);
	if (task->form.source == SourceFolder)
		listfolder(task);
	else
		listfile(task);
}

static void
shuffle(Wallpaper *wallpaper)
{
	size_t index, other;
	char *held;
	for (index = wallpaper->pathcount; index > 1; index--) {
		other = (size_t)rand() % index;
		held = wallpaper->paths[index - 1];
		wallpaper->paths[index - 1] = wallpaper->paths[other];
		wallpaper->paths[other] = held;
	}
}

static void
pathslisted(Job *job)
{
	Task *task = wl_container_of(job, task, job);
	Wallpaper *wallpaper;

	if (!wanted(task)) {
		droptask(task);
		return;
	}
	wallpaper = &task->monitor->wallpaper;
	forgetpaths(wallpaper);
	wallpaper->paths = task->paths;
	wallpaper->pathcount = task->pathcount;
	task->paths = NULL;
	task->pathcount = 0;
	if (wallpaper->form.order == OrderShuffle)
		shuffle(wallpaper);
	if (wallpaper->pathcount)
		drawfile(task->monitor, wallpaper->paths[wallpaper->position++]);
	else
		fprintf(stderr, "oranger: %s holds no images, so the slideshow %s stops until :reload\n",
				wallpaper->form.path, wallpaper->form.name);
	freetask(task);
}

/* the slideshow's next image; at its end, the :folder or :list is read again */
static void
nextwallpaper(Monitor *monitor)
{
	Wallpaper *wallpaper = &monitor->wallpaper;

	if (wallpaper->form.source == SourceImage)
		drawfile(monitor, wallpaper->form.path);
	else if (!slideshow(&wallpaper->form))
		drawwallpaper(monitor);
	else if (wallpaper->position < wallpaper->pathcount)
		drawfile(monitor, wallpaper->paths[wallpaper->position++]);
	else
		queuejob(&createtask(monitor, listpaths, pathslisted)->job);
}

static int
stepwallpaper(void *data)
{
	nextwallpaper(data);
	return 0;
}

/* Stops the slideshow and drops the image; a task under way is dropped when done. One whose first
 * listing is cut short starts anew when placed again. */
static void
stopwallpaper(Wallpaper *wallpaper)
{
	wallpaper->serial++;
	wl_event_source_timer_update(wallpaper->timer, 0);
	clearpane(&wallpaper->pane);
	wallpaper->width = wallpaper->height = 0;
	wallpaper->hasform = wallpaper->drawn;
}

void
createwallpaper(Monitor *monitor)
{
	monitor->wallpaper.pane = createpane(wallpapers);
	monitor->wallpaper.timer = wl_event_loop_add_timer(event_loop, stepwallpaper, monitor);
}

void
destroywallpaper(Monitor *monitor)
{
	Task *task;

	dropqueued(monitor);
	wl_list_for_each(task, &tasks, link) {
		if (task->monitor == monitor)
			task->monitor = NULL;
	}
	wl_event_source_remove(monitor->wallpaper.timer);
	forgetpaths(&monitor->wallpaper);
	wlr_scene_node_destroy(&monitor->wallpaper.pane.tree->node);
}

static int
sameform(const WallpaperForm *one, const WallpaperForm *other)
{
	return one->source == other->source && one->seconds == other->seconds && one->fit == other->fit
			&& one->order == other->order && !strcmp(one->path, other->path)
			&& one->builtin == other->builtin && one->color == other->color;
}

/* After the monitors change or a reload: a new form starts its slideshow again, a new size
 * draws the image shown again. A disabled monitor shows none and waits. */
void
placewallpaper(Monitor *monitor)
{
	Wallpaper *wallpaper = &monitor->wallpaper;
	WallpaperForm form;
	int enabled = monitor->wlr_output->enabled;

	if (!enabled) {
		stopwallpaper(wallpaper);
		return;
	}
	if (!monitorwallpaper(monitor->wlr_output, &form)) {
		stopwallpaper(wallpaper);
		forgetpaths(wallpaper);
		wallpaper->hasform = wallpaper->drawn = 0;
		return;
	}
	wlr_scene_node_set_position(&wallpaper->pane.tree->node, monitor->geometry.x, monitor->geometry.y);
	if (!wallpaper->hasform || !sameform(&wallpaper->form, &form)) {
		wallpaper->serial++;
		wl_event_source_timer_update(wallpaper->timer, 0);
		forgetpaths(wallpaper);
		wallpaper->hasform = 1;
		wallpaper->drawn = 0;
		wallpaper->form = form;
		nextwallpaper(monitor);
	} else if (wallpaper->drawn && (wallpaper->width != scaled(monitor->geometry.width, monitor->wlr_output->scale)
			|| wallpaper->height != scaled(monitor->geometry.height, monitor->wlr_output->scale))) {
		drawwallpaper(monitor);
	}
}
