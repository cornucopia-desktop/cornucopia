/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <fcntl.h>
#include "oranger.h"

/* Drags into and out of the trays.
 * In: a drag let go over a tray. The tray has no surface, so wlroots would cancel it; oranger
 * takes the drop itself: it has the source write its text/uri-list into a pipe and ends the drag.
 * Each URI read becomes an item where it was let go. One drop is read at a time.
 * Out: a held item leaving its tray is a drag of oranger's own source, run by wlroots as a
 * client's: a left drag moves, a right one copies. A move taken by a tray, or a link's taken by an
 * app, takes the item out; a path item an app took leaves with its file, as an app may take a
 * move and leave the file where it is. */

static struct {
	enum { Idle, Reading } state;
	struct wlr_data_source *source; /* NULL once its client destroyed it */
	struct wl_listener sourcedestroy;
	struct wl_event_source *reading;
	int side;
	double x, y; /* fractions of the tray */
	char *text;
	size_t length;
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

/* URIs to copy: a tray never takes a move, which would have the source delete its files. A
 * source that set no actions (older than version 3) copies. */
static int
offersuris(struct wlr_data_source *source)
{
	char **offered;
	if (source->actions >= 0 && !(source->actions & WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY))
		return 0;
	wl_array_for_each(offered, &source->mime_types) {
		if (!strcmp(*offered, "text/uri-list"))
			return 1;
	}
	return 0;
}

static void
sourcegone(struct wl_listener *listener, void *data)
{
	wl_list_remove(&drop.sourcedestroy.link);
	drop.source = NULL;
}

/* each line of text/uri-list that is no comment */
/* (hole tray-remote-image :tags (oranger pre-release) :sev gap) a remote image becomes a link item; it should be downloaded to a temp folder and taken as a path item. */
static void
takeuris(void)
{
	char *line, *rest;
	for (line = strtok_r(drop.text, "\r\n", &rest); line; line = strtok_r(NULL, "\r\n", &rest)) {
		if (*line != '#')
			additem(drop.side, line, drop.x, drop.y);
	}
}

static int
readdrop(int descriptor, uint32_t mask, void *data)
{
	char chunk[4096];
	ssize_t count;

	while ((count = read(descriptor, chunk, sizeof(chunk))) > 0) {
		drop.text = erealloc(drop.text, drop.length + (size_t)count + 1);
		memcpy(drop.text + drop.length, chunk, (size_t)count);
		drop.length += (size_t)count;
		drop.text[drop.length] = '\0';
	}
	if (count < 0 && errno == EAGAIN)
		return 0;

	if (drop.text)
		takeuris();
	if (drop.source) {
		wl_list_remove(&drop.sourcedestroy.link);
		wlr_data_source_dnd_finish(drop.source);
	}
	wl_event_source_remove(drop.reading);
	close(descriptor);
	free(drop.text);
	drop.text = NULL;
	drop.length = 0;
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
	int ends[2];

	if (!source || drop.state == Reading || !offersuris(source) || pipe(ends))
		return 0;
	fcntl(ends[0], F_SETFD, FD_CLOEXEC);
	fcntl(ends[1], F_SETFD, FD_CLOEXEC);
	fcntl(ends[0], F_SETFL, O_NONBLOCK);
	drop.state = Reading;
	drop.source = source;
	drop.sourcedestroy.notify = sourcegone;
	wl_signal_add(&source->events.destroy, &drop.sourcedestroy);
	drop.reading = wl_event_loop_add_fd(event_loop, ends[0], WL_EVENT_READABLE, readdrop, NULL);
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
	wlr_data_source_send(source, "text/uri-list", ends[1]);
	wlr_data_source_dnd_drop(source);
	wlr_seat_pointer_end_grab(seat);
	return 1;
}

static void
sendout(struct wlr_data_source *source, const char *type, int32_t descriptor)
{
	dprintf(descriptor, "%s\r\n", dragout.uri);
	close(descriptor);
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
