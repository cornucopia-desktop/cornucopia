/* See LICENSE file for copyright and license details. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include "oranger.h"
#include "forms.h"

/* Each monitor's (wallpaper ...) under the background layer. Images are read on one worker
 * thread, in the order asked, which hands each finished task back through a pipe. */

typedef struct {
	struct wl_list link;
	struct wl_list queuelink; /* while queued, under queuelock */
	Monitor *monitor; /* NULL once the monitor is gone */
	unsigned long serial;
	WallpaperForm form;
	char path[4096]; /* the file, for an :image, :folder or :list */
	PixelBuffer *buffer; /* the monitor's size, made on the main thread, filled on the task's */
	int read; /* the file decoded */
} Task;

static struct wl_list tasks; /* Task.link; the main thread's alone */
static struct wl_list queue; /* Task.queuelink: the tasks the worker has not begun */
static pthread_mutex_t queuelock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t queued = PTHREAD_COND_INITIALIZER;
static int stopping; /* under queuelock */
static pthread_t worker;
static int taskpipe[2];

EMBED(orangeslices, "assets/orange-slices-by-anastasiya-trefelova.png");
static const char *const builtins[][2] = { [BuiltinOrangeSlices] = { orangeslices, orangeslicesend } };

/* the region of the image, averaged into the box of the buffer: ARGB premultiplied */
static void
scaleinto(PixelBuffer *buffer, const raster_image *image, struct wlr_box region, struct wlr_box into)
{
	const uint8_t *pixel;
	uint64_t sums[4], count;
	int row, column, top, bottom, left, right, sourcerow, sourcecolumn, channel;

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
readtask(Task *task)
{
	raster_image image;

	if (task->form.source == SourceColor) {
		fill(task->buffer, (struct wlr_box){ 0, 0, task->buffer->width, task->buffer->height }, task->form.color);
		task->read = 1;
	} else if ((task->read = readimage(task, &image))) {
		/* (hole wallpaper-recolour :tags (oranger post-release-feature) :sev gap) an image of 16 colours or fewer is drawn as read; its colours should become the theme's base16 ones */
		compose(task->buffer, &image, task->form.fit);
		raster_free(&image);
	}
}

/* the worker thread: each queued task read and handed back, until stopped or the pipe is gone */
static void *
readtasks(void *data)
{
	Task *task;
	ssize_t written;

	for (;;) {
		pthread_mutex_lock(&queuelock);
		while (wl_list_empty(&queue) && !stopping)
			pthread_cond_wait(&queued, &queuelock);
		if (stopping) {
			pthread_mutex_unlock(&queuelock);
			return NULL;
		}
		task = wl_container_of(queue.next, task, queuelink);
		wl_list_remove(&task->queuelink);
		pthread_mutex_unlock(&queuelock);
		readtask(task);
		while ((written = write(taskpipe[1], &task, sizeof(task))) < 0 && errno == EINTR)
			;
		if (written != sizeof(task)) {
			fprintf(stderr, "oranger: cannot hand back a wallpaper, so no more are read\n");
			return NULL;
		}
	}
}

/* the monitor's tasks the worker has not begun, dropped */
static void
dropqueued(Monitor *monitor)
{
	Task *task, *next;
	struct wl_list dropped;

	wl_list_init(&dropped);
	pthread_mutex_lock(&queuelock);
	wl_list_for_each_safe(task, next, &queue, queuelink) {
		if (task->monitor == monitor) {
			wl_list_remove(&task->queuelink);
			wl_list_insert(&dropped, &task->queuelink);
		}
	}
	pthread_mutex_unlock(&queuelock);
	wl_list_for_each_safe(task, next, &dropped, queuelink) {
		wl_list_remove(&task->link);
		wlr_buffer_drop(&task->buffer->base);
		free(task);
	}
}

int
slideshow(const WallpaperForm *form)
{
	return form->source == SourceFolder || form->source == SourceList;
}

/* the file, built-in image or color drawn at the monitor's size, in place of the one shown when done */
static void
drawwallpaper(Monitor *monitor)
{
	Wallpaper *wallpaper = &monitor->wallpaper;
	Task *task = ecalloc(1, sizeof(*task));

	dropqueued(monitor);
	wallpaper->drawn = 1;
	task->monitor = monitor;
	task->serial = ++wallpaper->serial;
	task->form = wallpaper->form;
	snprintf(task->path, sizeof(task->path), "%s", wallpaper->path);
	task->buffer = createpixels(monitor->geometry, monitor->wlr_output->scale);
	wallpaper->width = task->buffer->width;
	wallpaper->height = task->buffer->height;
	wl_list_insert(&tasks, &task->link);
	pthread_mutex_lock(&queuelock);
	wl_list_insert(queue.prev, &task->queuelink);
	pthread_cond_signal(&queued);
	pthread_mutex_unlock(&queuelock);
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
addpath(Wallpaper *wallpaper, const char *path)
{
	wallpaper->paths = erealloc(wallpaper->paths, (wallpaper->pathcount + 1) * sizeof(*wallpaper->paths));
	wallpaper->paths[wallpaper->pathcount++] = strdup(path);
}

static void
forgetpaths(Wallpaper *wallpaper)
{
	size_t index;
	for (index = 0; index < wallpaper->pathcount; index++)
		free(wallpaper->paths[index]);
	free(wallpaper->paths);
	wallpaper->paths = NULL;
	wallpaper->pathcount = wallpaper->position = 0;
}

/* the files in the :folder, by name */
static void
listfolder(Wallpaper *wallpaper)
{
	DIR *folder = opendir(wallpaper->form.path);
	struct dirent *entry;
	struct stat status;
	char path[8192];

	if (!folder) {
		fprintf(stderr, "oranger: cannot open the wallpaper folder %s\n", wallpaper->form.path);
		return;
	}
	while ((entry = readdir(folder))) {
		snprintf(path, sizeof(path), "%s/%s", wallpaper->form.path, entry->d_name);
		if (entry->d_name[0] != '.' && !stat(path, &status) && S_ISREG(status.st_mode))
			addpath(wallpaper, path);
	}
	closedir(folder);
	qsort(wallpaper->paths, wallpaper->pathcount, sizeof(*wallpaper->paths), comparepaths);
}

/* the :list file's paths, one a line, in its order */
static void
listfile(Wallpaper *wallpaper)
{
	char *text = piece_text_read(wallpaper->form.path, TEXTMAXIMUM), *line, *next, path[4096];

	if (!text) {
		fprintf(stderr, "oranger: cannot read the wallpaper list %s\n", wallpaper->form.path);
		return;
	}
	for (line = text; *line; line = next) {
		next = line + strcspn(line, "\n");
		if (*next)
			*next++ = '\0';
		if (!*line)
			continue;
		if (forms_path(line, path, sizeof(path)))
			addpath(wallpaper, path);
		else
			fprintf(stderr, "oranger: %s: %s is neither a full path nor one starting with ~/\n", wallpaper->form.path, line);
	}
	free(text);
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

/* the slideshow's next image; at its end, the :folder or :list is read again */
static void
nextwallpaper(Monitor *monitor)
{
	Wallpaper *wallpaper = &monitor->wallpaper;

	if (wallpaper->form.source == SourceImage) {
		drawfile(monitor, wallpaper->form.path);
		return;
	}
	if (!slideshow(&wallpaper->form)) {
		drawwallpaper(monitor);
		return;
	}
	if (wallpaper->position == wallpaper->pathcount) {
		forgetpaths(wallpaper);
		if (wallpaper->form.source == SourceFolder)
			listfolder(wallpaper);
		else
			listfile(wallpaper);
		if (wallpaper->form.order == OrderShuffle)
			shuffle(wallpaper);
	}
	if (!wallpaper->pathcount) {
		fprintf(stderr, "oranger: %s holds no images, so the slideshow %s stops until :reload\n",
				wallpaper->form.path, wallpaper->form.name);
		return;
	}
	drawfile(monitor, wallpaper->paths[wallpaper->position++]);
}

static int
stepwallpaper(void *data)
{
	nextwallpaper(data);
	return 0;
}

static void
showtask(Monitor *monitor, Task *task)
{
	Wallpaper *wallpaper = &monitor->wallpaper;

	if (task->read) {
		showpixels(wallpaper->buffer, task->buffer, (struct wlr_box){ monitor->geometry.x, monitor->geometry.y,
				monitor->geometry.width, monitor->geometry.height });
	} else {
		fprintf(stderr, "oranger: cannot read the wallpaper %s\n",
				task->form.source == SourceBuiltin ? task->form.name : task->path);
		wlr_buffer_drop(&task->buffer->base);
	}
	if (slideshow(&wallpaper->form))
		wl_event_source_timer_update(wallpaper->timer, wallpaper->form.seconds * 1000);
}

static int
taskdone(int descriptor, uint32_t mask, void *data)
{
	Task *task;

	while (read(descriptor, &task, sizeof(task)) == sizeof(task)) {
		wl_list_remove(&task->link);
		if (task->monitor && task->serial == task->monitor->wallpaper.serial)
			showtask(task->monitor, task);
		else
			wlr_buffer_drop(&task->buffer->base);
		free(task);
	}
	return 0;
}

/* stops the slideshow and drops the image; a task under way is dropped when done */
static void
stopwallpaper(Wallpaper *wallpaper)
{
	wallpaper->serial++;
	wl_event_source_timer_update(wallpaper->timer, 0);
	wlr_scene_buffer_set_buffer(wallpaper->buffer, NULL);
	wallpaper->width = wallpaper->height = 0;
}

void
startwallpapers(void)
{
	wl_list_init(&tasks);
	wl_list_init(&queue);
	if (pipe(taskpipe) || fcntl(taskpipe[0], F_SETFL, O_NONBLOCK) || fcntl(taskpipe[0], F_SETFD, FD_CLOEXEC)
			|| fcntl(taskpipe[1], F_SETFD, FD_CLOEXEC))
		die("oranger: cannot make the wallpaper pipe");
	if (pthread_create(&worker, NULL, readtasks, NULL))
		die("oranger: cannot start the wallpaper thread");
	wl_event_loop_add_fd(event_loop, taskpipe[0], WL_EVENT_READABLE, taskdone, NULL);
	srand((unsigned int)time(NULL));
}

/* the worker ends once its task under way is done; the queued ones go with their monitors */
void
stopwallpapers(void)
{
	pthread_mutex_lock(&queuelock);
	stopping = 1;
	pthread_cond_signal(&queued);
	pthread_mutex_unlock(&queuelock);
	pthread_join(worker, NULL);
}

void
createwallpaper(Monitor *monitor)
{
	monitor->wallpaper.buffer = wlr_scene_buffer_create(wallpapers, NULL);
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
	wlr_scene_node_destroy(&monitor->wallpaper.buffer->node);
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
	wlr_scene_node_set_position(&wallpaper->buffer->node, monitor->geometry.x, monitor->geometry.y);
	if (!wallpaper->hasform || !sameform(&wallpaper->form, &form)) {
		wallpaper->serial++;
		wl_event_source_timer_update(wallpaper->timer, 0);
		forgetpaths(wallpaper);
		wallpaper->hasform = 1;
		wallpaper->drawn = 0;
		wallpaper->form = form;
		nextwallpaper(monitor);
	} else if (wallpaper->drawn && (wallpaper->width != (int)((float)monitor->geometry.width * monitor->wlr_output->scale + 0.5f)
			|| wallpaper->height != (int)((float)monitor->geometry.height * monitor->wlr_output->scale + 0.5f))) {
		drawwallpaper(monitor);
	}
}
