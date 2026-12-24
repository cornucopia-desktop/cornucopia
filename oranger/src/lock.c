/* See LICENSE file for copyright and license details. */
#include <fcntl.h>
#include "oranger.h"

/* A locked session shows its lock client's surfaces, or oranger's own lock screen while it has no
 * client: after (:lock), and when a client dies without unlocking. */

#define CLOCKTICK 1000 /* milliseconds */

static int answered(int descriptor, uint32_t mask, void *data);
static void coversession(void);
static void createlocksurface(struct wl_listener *listener, void *data);
static void destroysessionlock(struct wl_listener *listener, void *data);
static void drawlockline(PixelBuffer *buffer, Monitor *monitor, const char *text, int row, uint32_t color);
static void freelock(SessionLock *lock);
static void hidescreen(void);
static const char *lockmark(void);
static int screenshows(void);
static void showscreen(void);
static int tick(void *data);
static void unlock(void);
static void unlocksession(struct wl_listener *listener, void *data);

static struct wlr_session_lock_v1 *current_lock;

int lockshown;
static lock_state screen = {.answer = -1};
static lock_view shownview; /* what the monitors show of the screen */
static struct wl_event_source *clocksource; /* while the screen shows; see screenshows */
static struct wl_event_source *answersource; /* while a password is checked */

int
answered(int descriptor, uint32_t mask, void *data)
{
	int right = lock_answered(&screen);

	wl_event_source_remove(answersource);
	answersource = NULL;
	if (right)
		unlock();
	else
		drawlocks();
	return 0;
}

/* from here no window shows or gets input */
void
coversession(void)
{
	Monitor *monitor;
	int mark = open(lockmark(), O_WRONLY | O_CREAT | O_CLOEXEC, 0600);

	if (mark >= 0)
		close(mark);
	else
		fprintf(stderr, "oranger: cannot write %s, so a crash would not start locked\n", lockmark());
	focusclient(NULL);
	locked = 1;
	wl_list_for_each(monitor, &monitors, link)
		monitor->lockdrawn = 0;
	wlr_scene_node_set_enabled(&locked_background->node, 1);
	/* an exclusive layer keeps its focus through focusclient */
	wlr_seat_keyboard_clear_focus(seat);
	wlr_seat_pointer_clear_focus(seat);
	motionnotify(0, NULL, 0, 0, 0, 0);
}

void
createlocksurface(struct wl_listener *listener, void *data)
{
	SessionLock *lock = wl_container_of(listener, lock, new_surface);
	struct wlr_session_lock_surface_v1 *lock_surface = data;
	Monitor *monitor = lock_surface->output->data;
	struct wlr_scene_tree *scene_tree = lock_surface->surface->data
			= wlr_scene_subsurface_tree_create(lock->scene, lock_surface->surface);
	monitor->lock_surface = lock_surface;

	wlr_scene_node_set_position(&scene_tree->node, monitor->geometry.x, monitor->geometry.y);
	wlr_session_lock_surface_v1_configure(lock_surface, monitor->geometry.width, monitor->geometry.height);

	LISTEN(&lock_surface->events.destroy, &monitor->destroy_lock_surface, destroylocksurface);

	if (monitor == selectedmonitor)
		client_notify_enter(lock_surface->surface, wlr_seat_get_keyboard(seat));
}

void
destroylocksurface(struct wl_listener *listener, void *data)
{
	Monitor *monitor = wl_container_of(listener, monitor, destroy_lock_surface);
	struct wlr_session_lock_surface_v1 *surface, *lock_surface = monitor->lock_surface;

	monitor->lock_surface = NULL;
	wl_list_remove(&monitor->destroy_lock_surface.link);

	if (lock_surface->surface != seat->keyboard_state.focused_surface)
		return;

	if (locked && current_lock && !wl_list_empty(&current_lock->surfaces)) {
		surface = wl_container_of(current_lock->surfaces.next, surface, link);
		client_notify_enter(surface->surface, wlr_seat_get_keyboard(seat));
	} else if (!locked) {
		focusclient(focustop(selectedmonitor));
	} else {
		wlr_seat_keyboard_clear_focus(seat);
	}
}

void
destroysessionlock(struct wl_listener *listener, void *data)
{
	SessionLock *lock = wl_container_of(listener, lock, destroy);
	freelock(lock);
	showscreen();
}

void
drawlock(Monitor *monitor)
{
	int columnwidth = MAX(1, (int)cellheight / 2);
	struct wlr_box box = {.width = LOCK_COLUMNS * columnwidth, .height = LOCK_ROWS * (int)cellheight};
	uint32_t background = scheme[0x0], text = scheme[0x5];
	PixelBuffer *buffer;
	int cellwidth, height;

	if (!screenshows() || !monitor->wlr_output->enabled) {
		wlr_scene_buffer_set_buffer(monitor->lockbuffer, NULL);
		return;
	}
	box.x = monitor->geometry.x + (monitor->geometry.width - box.width) / 2;
	box.y = monitor->geometry.y + (monitor->geometry.height - box.height) / 2;
	loadfont(monitor);
	buffer = createpixels(box, monitor->wlr_output->scale);
	cellwidth = buffer->width / LOCK_COLUMNS;
	height = buffer->height / LOCK_ROWS;
	fill(buffer, (struct wlr_box){0, 0, buffer->width, buffer->height}, background);
	fillbox(buffer, (struct wlr_box){0, LOCK_ROW_FIELD * height, LOCK_COLUMNS * cellwidth, height},
			shapes_field(scheme[0x1], text, background));
	drawlockline(buffer, monitor, shownview.clock, LOCK_ROW_CLOCK, text);
	drawlockline(buffer, monitor, shownview.date, LOCK_ROW_DATE, scheme[0x4]);
	drawlockline(buffer, monitor, shownview.typed, LOCK_ROW_FIELD, text);
	drawlockline(buffer, monitor, shownview.message, LOCK_ROW_MESSAGE,
			screen.stage == LOCK_CHECKING ? scheme[0x4] : scheme[0x8]);
	showpixels(monitor->lockbuffer, buffer, box);
}

/* centered in the row */
void
drawlockline(PixelBuffer *buffer, Monitor *monitor, const char *text, int row, uint32_t color)
{
	int length = labellength(text), cellwidth = (int)monitor->font.cell_width;

	if (monitor->fontloaded)
		drawlabel(buffer, monitor, text, (buffer->width - length * cellwidth) / 2,
				row * (buffer->height / LOCK_ROWS), length, color);
}

void
drawlocks(void)
{
	Monitor *monitor;
	float background[4];

	if (!locked)
		return;
	setcolor(background, scheme[0x0]);
	wlr_scene_rect_set_color(locked_background, background);
	shownview = lock_look(&screen, time(NULL));
	wl_list_for_each(monitor, &monitors, link)
		drawlock(monitor);
}

void
freelock(SessionLock *lock)
{
	wlr_seat_keyboard_notify_clear_focus(seat);
	wl_list_remove(&lock->new_surface.link);
	wl_list_remove(&lock->unlock.link);
	wl_list_remove(&lock->destroy.link);

	wlr_scene_node_destroy(&lock->scene->node);
	current_lock = NULL;
	free(lock);
}

void
hidescreen(void)
{
	Monitor *monitor;

	if (!screenshows())
		return;
	wl_event_source_remove(clocksource);
	clocksource = NULL;
	if (answersource)
		wl_event_source_remove(answersource);
	answersource = NULL;
	lock_end(&screen);
	wl_list_for_each(monitor, &monitors, link)
		drawlock(monitor);
}

/* a frame of the monitor went out, or it already showed the latest one */
void
lockframe(Monitor *monitor)
{
	Monitor *other;

	if (!locked || lockshown)
		return;
	monitor->lockdrawn = 1;
	wl_list_for_each(other, &monitors, link) {
		if (other->wlr_output->enabled && !other->lockdrawn)
			return;
	}
	lockshown = 1;
	report();
}

/* a pressed key's character; returns whether oranger's own screen took it */
int
lockkey(uint32_t character)
{
	if (!screenshows())
		return 0;
	lock_type(&screen, character);
	if (screen.stage == LOCK_CHECKING && !answersource)
		answersource = wl_event_loop_add_fd(event_loop, screen.answer, WL_EVENT_READABLE, answered, NULL);
	drawlocks();
	return 1;
}

/* There while the session is locked, so an oranger started after a crash begins locked. */
const char *
lockmark(void)
{
	static char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/oranger.locked", getenv("XDG_RUNTIME_DIR"));
	return path;
}

/* oranger quits because it was asked to, so the next one starts unlocked */
void
locksettled(void)
{
	unlink(lockmark());
}

void
lockscreen(const Arg *argument)
{
	if (locked)
		return;
	coversession();
	showscreen();
}

void
locksession(struct wl_listener *listener, void *data)
{
	struct wlr_session_lock_v1 *session_lock = data;
	SessionLock *lock;

	if (current_lock) {
		wlr_session_lock_v1_destroy(session_lock);
		return;
	}
	lock = session_lock->data = ecalloc(1, sizeof(*lock));
	if (!locked)
		coversession();
	hidescreen();

	lock->scene = wlr_scene_tree_create(layers[LyrBlock]);
	current_lock = lock->lock = session_lock;

	LISTEN(&session_lock->events.new_surface, &lock->new_surface, createlocksurface);
	LISTEN(&session_lock->events.destroy, &lock->destroy, destroysessionlock);
	LISTEN(&session_lock->events.unlock, &lock->unlock, unlocksession);

	wlr_session_lock_v1_send_locked(session_lock);
}

/* oranger's own, not a client's */
int
screenshows(void)
{
	return clocksource != NULL;
}

void
showscreen(void)
{
	lock_begin(&screen);
	clocksource = wl_event_loop_add_timer(event_loop, tick, NULL);
	wl_event_source_timer_update(clocksource, CLOCKTICK);
	drawlocks();
}

int
tick(void *data)
{
	lock_view view = lock_look(&screen, time(NULL));

	if (memcmp(&view, &shownview, sizeof(view)))
		drawlocks();
	wl_event_source_timer_update(clocksource, CLOCKTICK);
	return 0;
}

void
unlock(void)
{
	hidescreen();
	locksettled();
	locked = lockshown = 0;
	wlr_scene_node_set_enabled(&locked_background->node, 0);
	focusclient(focustop(selectedmonitor));
	motionnotify(0, NULL, 0, 0, 0, 0);
	report();
}

void
unlocksession(struct wl_listener *listener, void *data)
{
	SessionLock *lock = wl_container_of(listener, lock, unlock);
	freelock(lock);
	unlock();
}

int
waslocked(void)
{
	return access(lockmark(), F_OK) == 0;
}
