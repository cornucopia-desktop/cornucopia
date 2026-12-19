/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <fcntl.h>
#include "oranger.h"

/* Drags into and out of the trays.
 * In: a drag let go over a tray. The tray has no surface, so wlroots would cancel it; oranger
 * takes the drop itself: it has the source write its text/uri-list into a pipe and ends the drag.
 * Each URI read becomes an item where it was let go. When some are remote and the source also
 * offers image/png, as a browser does for an image, the remote ones are taken as that image, saved
 * under $XDG_RUNTIME_DIR/oranger/drops (so it and its item go at logout). One drop is read at a time.
 * Out: a held item leaving its tray is a drag of oranger's own source, run by wlroots as a
 * client's: a left drag moves, a right one copies. A move taken by a tray, or a link's taken by an
 * app, takes the item out; a path item an app took leaves with its file, as an app may take a
 * move and leave the file where it is. */

#define URISLIMIT (1 << 20)
#define IMAGELIMIT (64 << 20)

typedef struct {
	char *bytes; /* ends in a '\0' past length */
	size_t length, capacity;
	int failed; /* past its limit, or out of memory: none of it is taken */
} Received;

/* a drop's image, written on the worker's thread; the drop's items come once it is */
typedef struct {
	Job job;
	char path[PATH_MAX];
	Received uris, image;
	int saved;
	int side;
	double x, y;
} ImageSave;

static struct {
	enum { Idle, ReadingURIs, ReadingImage } state;
	struct wlr_data_source *source; /* NULL once its client destroyed it */
	struct wl_listener sourcedestroy;
	struct wl_event_source *reading;
	int side;
	double x, y; /* fractions of the tray */
	Received uris, image;
} drop;

static struct {
	enum { NoDragOut, DragOut } state; /* DragOut: the source lives, until wlroots destroys it */
	enum { OntoApp, OntoTray } onto;
	struct wlr_data_source source;
	int side;
	char *uri;
	struct wlr_scene_buffer *picture;
	struct wl_listener dragdestroy;
} dragout;

static int
offers(struct wlr_data_source *source, const char *type)
{
	char **offered;
	wl_array_for_each(offered, &source->mime_types) {
		if (!strcmp(*offered, type))
			return 1;
	}
	return 0;
}

/* URIs to copy: a tray never takes a move, which would have the source delete its files. A
 * source that set no actions (older than version 3) copies. */
static int
offersuris(struct wlr_data_source *source)
{
	if (source->actions >= 0 && !(source->actions & WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY))
		return 0;
	return offers(source, "text/uri-list");
}

static void
sourcegone(struct wl_listener *listener, void *data)
{
	wl_list_remove(&drop.sourcedestroy.link);
	drop.source = NULL;
}

/* a line of text/uri-list naming no file; the line may run on past its URI */
static int
isremote(const char *line)
{
	return !strchr("#\r\n", *line) && strncmp(line, "file://", 7);
}

/* each line of text/uri-list that is no comment, the remote ones as the image at path when there is one */
static void
takeuris(char *uris, const char *path, int side, double x, double y)
{
	char image[URIMAX];
	char *line, *rest;

	for (line = strtok_r(uris, "\r\n", &rest); line; line = strtok_r(NULL, "\r\n", &rest)) {
		if (*line != '#' && !(path && isremote(line))) /* strtok_r drops blank lines */
			additem(side, line, x, y);
	}
	if (path) {
		fileuri(image, path);
		additem(side, image, x, y);
	}
	itemschanged();
}

static void
saveimage(Job *job)
{
	ImageSave *save = wl_container_of(job, save, job);
	int descriptor;

	piece_parents_make(save->path, 0755);
	if ((descriptor = open(save->path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644)) < 0)
		return;
	save->saved = writeall(descriptor, save->image.bytes, save->image.length);
	close(descriptor);
	if (!save->saved)
		unlink(save->path);
}

static void
imagesaved(Job *job)
{
	ImageSave *save = wl_container_of(job, save, job);

	if (!save->saved)
		fprintf(stderr, "oranger: cannot write a dropped image to %s, so it is taken as a link\n", save->path);
	takeuris(save->uris.bytes, save->saved ? save->path : NULL, save->side, save->x, save->y);
	free(save->uris.bytes);
	free(save->image.bytes);
	free(save);
}

/* the drop's items, at once or once its image is written */
static void
takedrop(void)
{
	static unsigned int saved;
	ImageSave *save;

	if (!drop.image.length) {
		takeuris(drop.uris.bytes, NULL, drop.side, drop.x, drop.y);
		return;
	}
	save = ecalloc(1, sizeof(*save));
	save->job.work = saveimage;
	save->job.done = imagesaved;
	/* main refuses to start without XDG_RUNTIME_DIR */
	snprintf(save->path, sizeof(save->path), "%s/oranger/drops/drop-%lld-%u.png", getenv("XDG_RUNTIME_DIR"),
			(long long)time(NULL), saved++);
	save->uris = drop.uris;
	save->image = drop.image;
	save->side = drop.side;
	save->x = drop.x;
	save->y = drop.y;
	drop.uris = drop.image = (Received){0}; /* the job's now */
	queuejob(&save->job);
}

static int
wantsimage(void)
{
	char *line;
	if (!drop.source || !offers(drop.source, "image/png"))
		return 0;
	for (line = drop.uris.bytes; line; line = strchr(line, '\n')) {
		line += *line == '\n';
		if (isremote(line))
			return 1;
	}
	return 0;
}

static int readdrop(int descriptor, uint32_t mask, void *data);

/* the chunk after what was received; returns 0, failed set, past limit or out of memory */
static int
keep(Received *received, const char *chunk, size_t count, size_t limit)
{
	size_t capacity = received->capacity ? received->capacity : 4096;
	char *grown;

	if (count > limit - received->length) {
		received->failed = 1;
		return 0;
	}
	while (capacity < received->length + count + 1)
		capacity *= 2;
	if (capacity != received->capacity) {
		if (!(grown = realloc(received->bytes, capacity))) {
			received->failed = 1;
			return 0;
		}
		received->bytes = grown;
		received->capacity = capacity;
	}
	memcpy(received->bytes + received->length, chunk, count);
	received->length += count;
	received->bytes[received->length] = '\0';
	return 1;
}

/* the source writes that type into a pipe, read by readdrop; returns whether it began */
static int
receive(const char *type)
{
	int ends[2];
	if (pipe(ends))
		return 0;
	fcntl(ends[0], F_SETFD, FD_CLOEXEC);
	fcntl(ends[1], F_SETFD, FD_CLOEXEC);
	fcntl(ends[0], F_SETFL, O_NONBLOCK);
	drop.reading = wl_event_loop_add_fd(event_loop, ends[0], WL_EVENT_READABLE, readdrop, NULL);
	wlr_data_source_send(drop.source, type, ends[1]);
	return 1;
}

static int
readdrop(int descriptor, uint32_t mask, void *data)
{
	Received *received = drop.state == ReadingURIs ? &drop.uris : &drop.image;
	size_t limit = drop.state == ReadingURIs ? URISLIMIT : IMAGELIMIT;
	char chunk[4096];
	ssize_t count;

	while ((count = read(descriptor, chunk, sizeof(chunk))) > 0 || (count < 0 && errno == EINTR)) {
		if (count > 0 && !keep(received, chunk, (size_t)count, limit))
			break;
	}
	if (count < 0 && errno == EAGAIN)
		return 0;
	wl_event_source_remove(drop.reading);
	close(descriptor);
	if (received->failed) {
		fprintf(stderr, "oranger: a drop past %zu bytes, or out of memory: it is not taken\n", limit);
		free(received->bytes);
		*received = (Received){0};
	}

	if (drop.state == ReadingURIs && wantsimage()) {
		drop.state = ReadingImage;
		if (receive("image/png"))
			return 0;
	}
	if (drop.uris.bytes)
		takedrop();
	if (drop.source) {
		wl_list_remove(&drop.sourcedestroy.link);
		wlr_data_source_dnd_finish(drop.source);
	}
	free(drop.uris.bytes);
	free(drop.image.bytes);
	drop.uris = drop.image = (Received){0};
	drop.state = Idle;
	return 0;
}

/* The drag let go at x, y over the monitor's tray, when its source offers URIs; returns whether
 * the drop was taken. The drag is over either way once the button is up. */
int
droponto(Monitor *monitor, int side, double x, double y)
{
	struct wlr_data_source *source = seat->drag ? seat->drag->source : NULL;
	struct wlr_box *tray = &monitor->trays[side].box;
	enum wl_data_device_manager_dnd_action action;

	if (!source || drop.state != Idle || !offersuris(source))
		return 0;
	drop.source = source;
	if (!receive("text/uri-list"))
		return 0;
	drop.state = ReadingURIs;
	drop.sourcedestroy.notify = sourcegone;
	wl_signal_add(&source->events.destroy, &drop.sourcedestroy);
	drop.side = side;
	drop.x = (x - tray->x) / tray->width;
	drop.y = (y - tray->y) / tray->height;
	if (source == &dragout.source)
		dragout.onto = OntoTray;

	/* a move only from oranger's own left drag; an item let go back on its own tray moves within it */
	action = source->compositor_action & source->actions & WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE
			&& !(source == &dragout.source && side == dragout.side)
			? WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE : WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY;
	wlr_data_source_accept(source, wl_display_next_serial(display), "text/uri-list");
	wlr_data_source_dnd_action(source, action);
	wlr_data_source_dnd_drop(source);
	wlr_seat_pointer_end_grab(seat);
	return 1;
}

/* a URI written to an app's pipe as it takes it */
typedef struct {
	int descriptor;
	char *text;
	size_t length, written;
	struct wl_event_source *writable;
} Handout;

static void
handoutend(Handout *handout)
{
	if (handout->writable)
		wl_event_source_remove(handout->writable);
	close(handout->descriptor);
	free(handout->text);
	free(handout);
}

/* returns whether some is left to write once the pipe takes more */
static int
handoutwrite(Handout *handout)
{
	ssize_t count;

	while (handout->written < handout->length) {
		count = write(handout->descriptor, handout->text + handout->written, handout->length - handout->written);
		if (count > 0)
			handout->written += (size_t)count;
		else if (count < 0 && errno == EAGAIN)
			return 1;
		else if (count == 0 || errno != EINTR)
			return 0;
	}
	return 0;
}

static int
handoutwritable(int descriptor, uint32_t mask, void *data)
{
	Handout *handout = data;

	if ((mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) || !handoutwrite(handout))
		handoutend(handout);
	return 0;
}

static void
sendout(struct wlr_data_source *source, const char *type, int32_t descriptor)
{
	Handout *handout = calloc(1, sizeof(*handout));

	if (!handout) {
		close(descriptor);
		return;
	}
	handout->descriptor = descriptor;
	handout->length = strlen(dragout.uri) + 2;
	if (!(handout->text = malloc(handout->length + 1))) {
		handoutend(handout);
		return;
	}
	snprintf(handout->text, handout->length + 1, "%s\r\n", dragout.uri);
	fcntl(descriptor, F_SETFL, O_NONBLOCK);
	if (!handoutwrite(handout) || !(handout->writable = wl_event_loop_add_fd(event_loop, descriptor,
			WL_EVENT_WRITABLE, handoutwritable, handout)))
		handoutend(handout);
}

static void
finishout(struct wlr_data_source *source)
{
	if (source->current_dnd_action != WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE)
		return;
	if (dragout.onto == OntoTray)
		removeuri(dragout.side, dragout.uri);
	else
		removelink(dragout.side, dragout.uri);
}

/* wlroots frees the types; the source is ours to keep */
static void
endout(struct wlr_data_source *source)
{
	free(dragout.uri);
	dragout.uri = NULL;
	dragout.state = NoDragOut;
}

static const struct wlr_data_source_impl dragoutimpl = {
	.send = sendout,
	.dnd_finish = finishout,
	.destroy = endout,
};

static void
dragended(struct wl_listener *listener, void *data)
{
	wl_list_remove(&dragout.dragdestroy.link);
	if (dragout.picture)
		wlr_scene_node_destroy(&dragout.picture->node);
	dragout.picture = NULL;
}

/* The item of that URI leaves its tray as a drag preferring action, copy or move, the pointer
 * carrying its picture; returns whether it began. wlr_drag_create reads the seat from a client of
 * it: oranger is none, and with a source the drag uses that client for nothing else, so any one
 * serves. */
int
dragitemout(int side, const char *uri, uint32_t action, PixelBuffer *picture, float scale)
{
	struct wlr_seat_client *anyclient;
	struct wlr_drag *drag;
	char **type;

	if (seat->drag || wl_list_empty(&seat->clients)) {
		if (picture)
			wlr_buffer_drop(&picture->base);
		return 0;
	}
	if (dragout.state == DragOut)
		wlr_data_source_destroy(&dragout.source); /* the last one, finished but not yet destroyed */
	wlr_data_source_init(&dragout.source, &dragoutimpl);
	type = wl_array_add(&dragout.source.mime_types, sizeof(*type));
	*type = strdup("text/uri-list");
	dragout.source.actions = WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY | action;
	dragout.source.compositor_action = action;
	dragout.state = DragOut;
	dragout.onto = OntoApp;
	dragout.side = side;
	dragout.uri = strdup(uri);

	anyclient = wl_container_of(seat->clients.next, anyclient, link);
	drag = wlr_drag_create(anyclient, &dragout.source, NULL);
	dragout.dragdestroy.notify = dragended;
	wl_signal_add(&drag->events.destroy, &dragout.dragdestroy);
	if (picture) {
		dragout.picture = wlr_scene_buffer_create(drag_icon, NULL);
		showpixels(dragout.picture, picture, (struct wlr_box){
			.x = (int)(-picture->width / 2 / scale), .y = (int)(-picture->height / 2 / scale),
			.width = (int)(picture->width / scale), .height = (int)(picture->height / scale) });
	}
	wlr_seat_start_pointer_drag(seat, drag, seat->pointer_state.grab_serial);
	return 1;
}
