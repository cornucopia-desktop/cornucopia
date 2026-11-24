/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <fcntl.h>
#include "oranger.h"

/* A drag let go over a tray. The tray has no surface, so wlroots would cancel it; oranger takes
 * the drop itself: it copies, has the source write its text/uri-list into a pipe, and ends the
 * drag. Each URI read becomes an item where it was let go. One drop is read at a time. */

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
		wlr_data_source_dnd_finish(drop.source);
		wl_list_remove(&drop.sourcedestroy.link);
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

	wlr_data_source_accept(source, wl_display_next_serial(display), "text/uri-list");
	wlr_data_source_dnd_action(source, WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
	wlr_data_source_send(source, "text/uri-list", ends[1]);
	wlr_data_source_dnd_drop(source);
	wlr_seat_pointer_end_grab(seat);
	return 1;
}
