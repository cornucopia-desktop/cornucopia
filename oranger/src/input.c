/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static void addinputdevice(struct wlr_input_device *device);
static struct xkb_keymap *compilekeymap(void);
static void configurepointer(struct wlr_pointer *pointer);
static void createkeyboard(struct wlr_keyboard *keyboard);
static void createpointer(struct wlr_pointer *pointer);
static void cursorconstrain(struct wlr_pointer_constraint_v1 *constraint);
static void cursorwarptohint(void);
static void destroydragicon(struct wl_listener *listener, void *data);
static void destroyidleinhibitor(struct wl_listener *listener, void *data);
static void destroyinputdevice(struct wl_listener *listener, void *data);
static void destroypointerconstraint(struct wl_listener *listener, void *data);
static int keybinding(uint32_t modifiers, xkb_keysym_t symbol);
static void keypress(struct wl_listener *listener, void *data);
static void keypressmod(struct wl_listener *listener, void *data);
static int keyrepeat(void *data);
static void pointerfocus(Client *client, struct wlr_surface *surface,
		double surfacex, double surfacey, uint32_t time);
static void xytonode(double layoutx, double layouty, struct wlr_surface **foundsurface,
		Client **foundclient, LayerSurface **foundlayer, double *nodex, double *nodey);

typedef struct {
	struct wlr_input_device *device;
	struct wl_list link;
	struct wl_listener destroy;
} InputDevice;

static struct wlr_pointer_constraint_v1 *active_constraint;
static int grabx, graby; /* client-relative */
/* keyboard_group's keyboards and every pointer, which a reload configures again */
static struct wl_list inputdevices = { &inputdevices, &inputdevices };

int stayawake;

void
addinputdevice(struct wlr_input_device *device)
{
	InputDevice *input = ecalloc(1, sizeof(*input));
	input->device = device;
	wl_list_insert(&inputdevices, &input->link);
	LISTEN(&device->events.destroy, &input->destroy, destroyinputdevice);
}

void
axisnotify(struct wl_listener *listener, void *data)
{
	/* This event is forwarded by the cursor when a pointer emits an axis event,
	 * for example when you move the scroll wheel. */
	struct wlr_pointer_axis_event *event = data;
	Monitor *monitor = xytomon(cursor->x, cursor->y);
	wlr_idle_notifier_v1_notify_activity(idle_notifier, seat);

	/* a wheel notch over a tab row steps through its tabs, as in i3 */
	if (!locked && monitor && wlr_box_contains_point(&monitor->tabrow, cursor->x, cursor->y)) {
		if (event->source == WL_POINTER_AXIS_SOURCE_WHEEL && event->orientation == WL_POINTER_AXIS_VERTICAL_SCROLL
				&& event->delta != 0) {
			selectedmonitor = monitor;
			focustab(&(Arg){.integer = event->delta > 0 ? +1 : -1});
		}
		return;
	}
	/* TODO: allow usage of scroll wheel for mousebindings, it can be implemented
	 * by checking the event's orientation and the delta of the event */
	/* Notify the client with pointer focus of the axis event. */
	wlr_seat_pointer_notify_axis(seat,
			event->time_msec, event->orientation, event->delta,
			event->delta_discrete, event->source, event->relative_direction);
}

void
buttonpress(struct wl_listener *listener, void *data)
{
	struct wlr_pointer_button_event *event = data;
	struct wlr_keyboard *keyboard;
	struct wlr_surface *surface;
	uint32_t modifiers;
	Client *client;
	LayerSurface *layer;
	const Button *binding;
	Monitor *monitor;
	int side;

	wlr_idle_notifier_v1_notify_activity(idle_notifier, seat);

	switch (event->state) {
	case WL_POINTER_BUTTON_STATE_PRESSED:
		cursor_mode = CurPressed;
		selectedmonitor = xytomon(cursor->x, cursor->y);
		if (locked)
			break;

		/* a surface over the tab row or a tray, like a popup, takes the press itself; a press on no
		 * surface (the wallpaper, a tray, the tab row) takes the keyboard from an on-demand layer */
		xytonode(cursor->x, cursor->y, &surface, &client, &layer, NULL, NULL);
		if (!surface)
			unfocuslayer();
		if (!surface && selectedmonitor && wlr_box_contains_point(&selectedmonitor->tabrow, cursor->x, cursor->y)) {
			if ((client = tabunder(selectedmonitor, cursor->x)))
				selecttab(client);
			return;
		}
		/* then the press goes on to the seat, which has no surface here: a drag out needs it seen */
		if (!surface && selectedmonitor && trayat(selectedmonitor, cursor->x, cursor->y, &side)) {
			if (event->button == BTN_RIGHT
					&& rightpressitem(selectedmonitor, side, cursor->x, cursor->y, event->time_msec))
				break;
			if ((event->button == BTN_LEFT || event->button == BTN_RIGHT)
					&& pressitem(selectedmonitor, side, cursor->x, cursor->y, event->button))
				cursor_mode = CurItem;
			break;
		}

		/* Change focus if the button was _pressed_ over a client or an on-demand layer */
		if (client && (!client_is_unmanaged(client) || client_wants_focus(client)))
			focusclient(client);
		else if (layer)
			focuslayer(layer);

		keyboard = wlr_seat_get_keyboard(seat);
		modifiers = keyboard ? wlr_keyboard_get_modifiers(keyboard) : 0;
		for (binding = buttons; binding < buttons + buttoncount; binding++) {
			if (CLEANMASK(modifiers) == CLEANMASK(binding->modifiers) &&
					event->button == binding->button && binding->function) {
				binding->function(&binding->argument);
				return;
			}
		}
		break;
	case WL_POINTER_BUTTON_STATE_RELEASED:
		/* If you released any buttons, we exit interactive move/resize mode. */
		/* TODO: should reset to the pointer focus's current setcursor */
		if (!locked && seat->drag && (monitor = xytomon(cursor->x, cursor->y))
				&& trayat(monitor, cursor->x, cursor->y, &side) && droponto(monitor, side, cursor->x, cursor->y)) {
			cursor_mode = CurNormal;
			break;
		}
		if (cursor_mode == CurItem) {
			cursor_mode = CurNormal;
			releaseitem();
			break;
		}
		if (!locked && cursor_mode != CurNormal && cursor_mode != CurPressed) {
			wlr_cursor_set_xcursor(cursor, cursor_manager, "default");
			cursor_mode = CurNormal;
			/* Drop the window off on its new monitor */
			selectedmonitor = xytomon(cursor->x, cursor->y);
			setmon(grabclient, selectedmonitor, selectedmonitor->tag);
			grabclient = NULL;
			return;
		}
		cursor_mode = CurNormal;
		break;
	}
	/* If the event wasn't handled by the compositor, notify the client with
	 * pointer focus that a button press has occurred */
	wlr_seat_pointer_notify_button(seat,
			event->time_msec, event->button, event->state);
}

void
checkidleinhibitor(struct wlr_surface *exclude)
{
	int inhibited = stayawake, unused_layoutx, unused_layouty;
	struct wlr_idle_inhibitor_v1 *inhibitor;
	wl_list_for_each(inhibitor, &idle_inhibit_manager->inhibitors, link) {
		struct wlr_surface *surface = wlr_surface_get_root_surface(inhibitor->surface);
		struct wlr_scene_tree *tree = surface->data;
		if (exclude != surface && (!idlewhenhidden || (!tree
				|| wlr_scene_node_coords(&tree->node, &unused_layoutx, &unused_layouty)))) {
			inhibited = 1;
			break;
		}
	}

	wlr_idle_notifier_v1_set_inhibited(idle_notifier, inhibited);
}

/* (:stayawake on|off|toggle) */
void
setstayawake(const Arg *argument)
{
	stayawake = switched(stayawake, argument);
	checkidleinhibitor(NULL);
	printstatus();
}

/* the configured keymap, or xkb's default when the config names no such layout */
struct xkb_keymap *
compilekeymap(void)
{
	struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	struct xkb_keymap *keymap = xkb_keymap_new_from_names(context, &xkb_rules, XKB_KEYMAP_COMPILE_NO_FLAGS);

	if (!keymap) {
		fprintf(stderr, "oranger: the keyboard's layout, variant, options or model do not compile, so xkb's default is used\n");
		keymap = xkb_keymap_new_from_names(context, NULL, XKB_KEYMAP_COMPILE_NO_FLAGS);
	}
	if (!keymap)
		die("failed to compile keymap");
	xkb_context_unref(context);
	return keymap;
}

/* after a reload */
void
configureinput(void)
{
	struct xkb_keymap *keymap = compilekeymap();
	struct wlr_keyboard *group = &keyboard_group->wlr_group->keyboard;
	char *keymaptext = xkb_keymap_get_as_string(keymap, XKB_KEYMAP_FORMAT_TEXT_V1);
	/* a new keymap is a new xkb state, which loses caps and num lock */
	int newkeymap = !keymaptext || !group->keymap_string || strcmp(keymaptext, group->keymap_string);
	InputDevice *input;

	free(keymaptext);
	if (newkeymap)
		wlr_keyboard_set_keymap(group, keymap);
	wlr_keyboard_set_repeat_info(group, repeat_rate, repeat_delay);
	wl_list_for_each(input, &inputdevices, link) {
		if (input->device->type != WLR_INPUT_DEVICE_KEYBOARD)
			configurepointer(wlr_pointer_from_input_device(input->device));
		else if (newkeymap)
			wlr_keyboard_set_keymap(wlr_keyboard_from_input_device(input->device), keymap);
	}
	xkb_keymap_unref(keymap);
}

void
configurepointer(struct wlr_pointer *pointer)
{
	struct libinput_device *device;
	if (!wlr_input_device_is_libinput(&pointer->base)
			|| !(device = wlr_libinput_get_device_handle(&pointer->base)))
		return;

	if (libinput_device_config_tap_get_finger_count(device)) {
		libinput_device_config_tap_set_enabled(device, tap_to_click);
		libinput_device_config_tap_set_drag_enabled(device, tap_and_drag);
		libinput_device_config_tap_set_drag_lock_enabled(device, drag_lock);
		libinput_device_config_tap_set_button_map(device, button_map);
	}

	if (libinput_device_config_scroll_has_natural_scroll(device))
		libinput_device_config_scroll_set_natural_scroll_enabled(device, natural_scrolling);

	if (libinput_device_config_dwt_is_available(device))
		libinput_device_config_dwt_set_enabled(device, disable_while_typing);

	if (libinput_device_config_left_handed_is_available(device))
		libinput_device_config_left_handed_set(device, left_handed);

	if (libinput_device_config_middle_emulation_is_available(device))
		libinput_device_config_middle_emulation_set_enabled(device, middle_button_emulation);

	if (libinput_device_config_scroll_get_methods(device) != LIBINPUT_CONFIG_SCROLL_NO_SCROLL)
		libinput_device_config_scroll_set_method(device, scroll_method);

	if (libinput_device_config_click_get_methods(device) != LIBINPUT_CONFIG_CLICK_METHOD_NONE)
		libinput_device_config_click_set_method(device, click_method);

	if (libinput_device_config_send_events_get_modes(device))
		libinput_device_config_send_events_set_mode(device, send_events_mode);

	if (libinput_device_config_accel_is_available(device)) {
		libinput_device_config_accel_set_profile(device, acceleration_profile);
		libinput_device_config_accel_set_speed(device, acceleration_speed);
	}
}

void
createidleinhibitor(struct wl_listener *listener, void *data)
{
	struct wlr_idle_inhibitor_v1 *idle_inhibitor = data;
	LISTEN_STATIC(&idle_inhibitor->events.destroy, destroyidleinhibitor);

	checkidleinhibitor(NULL);
}

void
createkeyboard(struct wlr_keyboard *keyboard)
{
	/* Set the keymap to match the group keymap */
	wlr_keyboard_set_keymap(keyboard, keyboard_group->wlr_group->keyboard.keymap);

	/* Add the new keyboard to the group */
	wlr_keyboard_group_add_keyboard(keyboard_group->wlr_group, keyboard);
	addinputdevice(&keyboard->base);
}

KeyboardGroup *
createkeyboardgroup(void)
{
	KeyboardGroup *group = ecalloc(1, sizeof(*group));
	struct xkb_keymap *keymap = compilekeymap();

	group->wlr_group = wlr_keyboard_group_create();
	group->wlr_group->data = group;
	wlr_keyboard_set_keymap(&group->wlr_group->keyboard, keymap);
	xkb_keymap_unref(keymap);

	wlr_keyboard_set_repeat_info(&group->wlr_group->keyboard, repeat_rate, repeat_delay);

	/* Set up listeners for keyboard events */
	LISTEN(&group->wlr_group->keyboard.events.key, &group->key, keypress);
	LISTEN(&group->wlr_group->keyboard.events.modifiers, &group->modifiers, keypressmod);

	group->key_repeat_source = wl_event_loop_add_timer(event_loop, keyrepeat, group);

	/* A seat can only have one keyboard, but this is a limitation of the
	 * Wayland protocol - not wlroots. We assign all connected keyboards to the
	 * same wlr_keyboard_group, which provides a single wlr_keyboard interface for
	 * all of them. Set this combined wlr_keyboard as the seat keyboard.
	 */
	wlr_seat_set_keyboard(seat, &group->wlr_group->keyboard);
	return group;
}

void
createpointer(struct wlr_pointer *pointer)
{
	configurepointer(pointer);
	addinputdevice(&pointer->base);
	wlr_cursor_attach_input_device(cursor, &pointer->base);
}

void
createpointerconstraint(struct wl_listener *listener, void *data)
{
	PointerConstraint *pointer_constraint = ecalloc(1, sizeof(*pointer_constraint));
	pointer_constraint->constraint = data;
	LISTEN(&pointer_constraint->constraint->events.destroy,
			&pointer_constraint->destroy, destroypointerconstraint);
}

void
cursorconstrain(struct wlr_pointer_constraint_v1 *constraint)
{
	if (active_constraint == constraint)
		return;

	if (active_constraint)
		wlr_pointer_constraint_v1_send_deactivated(active_constraint);

	active_constraint = constraint;
	wlr_pointer_constraint_v1_send_activated(constraint);
}

void
cursorframe(struct wl_listener *listener, void *data)
{
	/* This event is forwarded by the cursor when a pointer emits a frame
	 * event. Frame events are sent after regular pointer events to group
	 * multiple events together. For instance, two axis events may happen at the
	 * same time, in which case a frame event won't be sent in between. */
	/* Notify the client with pointer focus of the frame event. */
	wlr_seat_pointer_notify_frame(seat);
}

void
cursorwarptohint(void)
{
	Client *client = NULL;
	double surfacex = active_constraint->current.cursor_hint.x;
	double surfacey = active_constraint->current.cursor_hint.y;

	toplevel_from_wlr_surface(active_constraint->surface, &client, NULL);
	if (client && active_constraint->current.cursor_hint.enabled) {
		wlr_cursor_warp(cursor, NULL, surfacex + client->geometry.x + client->borderwidth, surfacey + client->geometry.y + client->borderwidth);
		wlr_seat_pointer_warp(active_constraint->seat, surfacex, surfacey);
	}
}

void
destroydragicon(struct wl_listener *listener, void *data)
{
	/* Focus enter isn't sent during drag, so refocus the focused node. */
	focusclient(focustop(selectedmonitor));
	motionnotify(0, NULL, 0, 0, 0, 0);
	wl_list_remove(&listener->link);
	free(listener);
}

void
destroyidleinhibitor(struct wl_listener *listener, void *data)
{
	/* `data` is the wlr_surface of the idle inhibitor being destroyed,
	 * at this point the idle inhibitor is still in the list of the manager */
	checkidleinhibitor(wlr_surface_get_root_surface(data));
	wl_list_remove(&listener->link);
	free(listener);
}

void
destroyinputdevice(struct wl_listener *listener, void *data)
{
	InputDevice *input = wl_container_of(listener, input, destroy);
	wl_list_remove(&input->link);
	wl_list_remove(&input->destroy.link);
	free(input);
}

void
destroypointerconstraint(struct wl_listener *listener, void *data)
{
	PointerConstraint *pointer_constraint = wl_container_of(listener, pointer_constraint, destroy);

	if (active_constraint == pointer_constraint->constraint) {
		cursorwarptohint();
		active_constraint = NULL;
	}

	wl_list_remove(&pointer_constraint->destroy.link);
	free(pointer_constraint);
}

void
destroykeyboardgroup(struct wl_listener *listener, void *data)
{
	KeyboardGroup *group = wl_container_of(listener, group, destroy);
	wl_event_source_remove(group->key_repeat_source);
	wl_list_remove(&group->key.link);
	wl_list_remove(&group->modifiers.link);
	wl_list_remove(&group->destroy.link);
	wlr_keyboard_group_destroy(group->wlr_group);
	free(group);
}

void
inputdevice(struct wl_listener *listener, void *data)
{
	/* This event is raised by the backend when a new input device becomes
	 * available. */
	struct wlr_input_device *device = data;

	switch (device->type) {
	case WLR_INPUT_DEVICE_KEYBOARD:
		createkeyboard(wlr_keyboard_from_input_device(device));
		break;
	case WLR_INPUT_DEVICE_POINTER:
		createpointer(wlr_pointer_from_input_device(device));
		break;
	default:
		/* TODO handle other input device types */
		break;
	}
}

int
keybinding(uint32_t modifiers, xkb_keysym_t symbol)
{
	/*
	 * Here we handle compositor keybindings. This is when the compositor is
	 * processing keys, rather than passing them on to the client for its own
	 * processing.
	 */
	const Key *key;
	for (key = keys; key < keys + keycount; key++) {
		if (CLEANMASK(modifiers) == CLEANMASK(key->modifiers)
				&& xkb_keysym_to_lower(symbol) == xkb_keysym_to_lower(key->symbol)
				&& key->function && (!locked || key->function == chvt)) {
			key->function(&key->argument);
			return 1;
		}
	}
	return 0;
}

void
keypress(struct wl_listener *listener, void *data)
{
	/* This event is raised when a key is pressed or released. */
	KeyboardGroup *group = wl_container_of(listener, group, key);
	struct wlr_keyboard_key_event *event = data;
	struct wlr_keyboard *keyboard = &group->wlr_group->keyboard;
	/* Translate libinput keycode -> xkbcommon */
	uint32_t keycode = event->keycode + 8;
	uint32_t modifiers = wlr_keyboard_get_modifiers(keyboard);
	const xkb_keysym_t *unshifted, *shifted;
	/* binds name the unshifted key, as sway's do; the shifted one is tried after */
	int unshiftedcount = xkb_keymap_key_get_syms_by_level(keyboard->keymap, keycode,
			xkb_state_key_get_layout(keyboard->xkb_state, keycode), 0, &unshifted);
	int shiftedcount = xkb_state_key_get_syms(keyboard->xkb_state, keycode, &shifted);
	xkb_keysym_t symbol = XKB_KEY_NoSymbol;
	int index, handled = 0;

	wlr_idle_notifier_v1_notify_activity(idle_notifier, seat);

	/* On _press_ attempt to process a compositor keybinding, of which a locked
	 * session has only vt. */
	if (event->state == WL_KEYBOARD_KEY_STATE_PRESSED) {
		for (index = 0; !handled && index < unshiftedcount; index++)
			handled = keybinding(modifiers, symbol = unshifted[index]);
		for (index = 0; !handled && index < shiftedcount; index++)
			handled = keybinding(modifiers, symbol = shifted[index]);
	}

	group->repeating = handled && group->wlr_group->keyboard.repeat_info.delay > 0;
	if (group->repeating) {
		group->modifiermask = modifiers;
		group->symbol = symbol;
		wl_event_source_timer_update(group->key_repeat_source,
				group->wlr_group->keyboard.repeat_info.delay);
	} else {
		wl_event_source_timer_update(group->key_repeat_source, 0);
	}

	if (handled)
		return;
	if (event->state == WL_KEYBOARD_KEY_STATE_PRESSED
			&& lockkey(xkb_state_key_get_utf32(keyboard->xkb_state, keycode)))
		return;

	wlr_seat_set_keyboard(seat, &group->wlr_group->keyboard);
	/* Pass unhandled keycodes along to the client. */
	wlr_seat_keyboard_notify_key(seat, event->time_msec,
			event->keycode, event->state);
}

void
keypressmod(struct wl_listener *listener, void *data)
{
	/* This event is raised when a modifier key, such as shift or alt, is
	 * pressed. We simply communicate this to the client. */
	KeyboardGroup *group = wl_container_of(listener, group, modifiers);

	wlr_seat_set_keyboard(seat, &group->wlr_group->keyboard);
	/* Send modifiers to the client. */
	wlr_seat_keyboard_notify_modifiers(seat,
			&group->wlr_group->keyboard.modifiers);
}

int
keyrepeat(void *data)
{
	KeyboardGroup *group = data;
	if (!group->repeating || group->wlr_group->keyboard.repeat_info.rate <= 0)
		return 0;

	wl_event_source_timer_update(group->key_repeat_source,
			1000 / group->wlr_group->keyboard.repeat_info.rate);

	keybinding(group->modifiermask, group->symbol);

	return 0;
}

void
motionabsolute(struct wl_listener *listener, void *data)
{
	/* This event is forwarded by the cursor when a pointer emits an _absolute_
	 * motion event, from 0..1 on each axis. This happens, for example, when
	 * wlroots is running under a Wayland window rather than KMS+DRM, and you
	 * move the mouse over the window. You could enter the window from any edge,
	 * so we have to warp the mouse there. Also, some hardware emits these events. */
	struct wlr_pointer_motion_absolute_event *event = data;
	double layoutx, layouty, deltax, deltay;

	if (!event->time_msec) /* this is 0 with virtual pointers */
		wlr_cursor_warp_absolute(cursor, &event->pointer->base, event->x, event->y);

	wlr_cursor_absolute_to_layout_coords(cursor, &event->pointer->base, event->x, event->y, &layoutx, &layouty);
	deltax = layoutx - cursor->x;
	deltay = layouty - cursor->y;
	motionnotify(event->time_msec, &event->pointer->base, deltax, deltay, deltax, deltay);
}

void
motionnotify(uint32_t time, struct wlr_input_device *device, double deltax, double deltay,
		double deltax_unaccelerated, double deltay_unaccelerated)
{
	double surfacex = 0, surfacey = 0, surfacex_confined, surfacey_confined;
	Client *client = NULL, *focusedclient = NULL;
	LayerSurface *layer = NULL;
	struct wlr_surface *surface = NULL;
	struct wlr_pointer_constraint_v1 *constraint;

	/* time is 0 in internal calls meant to restore pointer focus. */
	if (time) {
		wlr_relative_pointer_manager_v1_send_relative_motion(
				relative_pointer_manager, seat, (uint64_t)time * 1000,
				deltax, deltay, deltax_unaccelerated, deltay_unaccelerated);

		wl_list_for_each(constraint, &pointer_constraints->constraints, link)
			cursorconstrain(constraint);

		if (active_constraint && cursor_mode != CurResize && cursor_mode != CurMove) {
			toplevel_from_wlr_surface(active_constraint->surface, &client, NULL);
			if (client && active_constraint->surface == seat->pointer_state.focused_surface) {
				surfacex = cursor->x - client->geometry.x - client->borderwidth;
				surfacey = cursor->y - client->geometry.y - client->borderwidth;
				if (wlr_region_confine(&active_constraint->region, surfacex, surfacey,
						surfacex + deltax, surfacey + deltay, &surfacex_confined, &surfacey_confined)) {
					deltax = surfacex_confined - surfacex;
					deltay = surfacey_confined - surfacey;
				}

				if (active_constraint->type == WLR_POINTER_CONSTRAINT_V1_LOCKED)
					return;
			}
		}

		wlr_cursor_move(cursor, device, deltax, deltay);
		wlr_idle_notifier_v1_notify_activity(idle_notifier, seat);

		/* Update selmon (even while dragging a window) */
		if (followsmouse)
			selectedmonitor = xytomon(cursor->x, cursor->y);
	}

	/* The client under the pointer where it is now, after the move, and send the event along. */
	xytonode(cursor->x, cursor->y, &surface, &client, NULL, &surfacex, &surfacey);

	if (cursor_mode == CurPressed && !seat->drag
			&& surface != seat->pointer_state.focused_surface
			&& toplevel_from_wlr_surface(seat->pointer_state.focused_surface, &focusedclient, &layer) >= 0) {
		client = focusedclient;
		surface = seat->pointer_state.focused_surface;
		surfacex = cursor->x - (layer ? layer->scene->node.x : focusedclient->geometry.x);
		surfacey = cursor->y - (layer ? layer->scene->node.y : focusedclient->geometry.y);
	}

	/* Update drag icon's position */
	wlr_scene_node_set_position(&drag_icon->node, (int)round(cursor->x), (int)round(cursor->y));

	/* If we are currently grabbing the mouse, handle and return */
	if (cursor_mode == CurItem) {
		if (moveitem(cursor->x, cursor->y))
			cursor_mode = CurPressed;
		return;
	} else if (cursor_mode == CurMove) {
		/* Move the grabbed client to the new position. */
		resize(grabclient, (struct wlr_box){.x = (int)round(cursor->x) - grabx, .y = (int)round(cursor->y) - graby,
			.width = grabclient->geometry.width, .height = grabclient->geometry.height});
		return;
	} else if (cursor_mode == CurResize) {
		resize(grabclient, (struct wlr_box){.x = grabclient->geometry.x, .y = grabclient->geometry.y,
			.width = (int)round(cursor->x) - grabclient->geometry.x, .height = (int)round(cursor->y) - grabclient->geometry.y});
		return;
	}

	/* If there's no client surface under the cursor, set the cursor image to a
	 * default. This is what makes the cursor image appear when you move it
	 * off of a client or over its border. */
	if (!surface && !seat->drag)
		wlr_cursor_set_xcursor(cursor, cursor_manager, "default");

	pointerfocus(client, surface, surfacex, surfacey, time);
}

void
motionrelative(struct wl_listener *listener, void *data)
{
	/* This event is forwarded by the cursor when a pointer emits a _relative_
	 * pointer motion event (i.e. a delta) */
	struct wlr_pointer_motion_event *event = data;
	/* The cursor doesn't move unless we tell it to. The cursor automatically
	 * handles constraining the motion to the output layout, as well as any
	 * special configuration applied for the specific input device which
	 * generated the event. You can pass NULL for the device if you want to move
	 * the cursor around without any input. */
	motionnotify(event->time_msec, &event->pointer->base, event->delta_x, event->delta_y,
			event->unaccel_dx, event->unaccel_dy);
}

void
moveresize(const Arg *argument)
{
	if (cursor_mode != CurNormal && cursor_mode != CurPressed)
		return;
	xytonode(cursor->x, cursor->y, NULL, &grabclient, NULL, NULL, NULL);
	/* only a child moves; a tab fills the area */
	if (!grabclient || client_is_unmanaged(grabclient) || grabclient->isfullscreen || !client_get_parent(grabclient))
		return;

	switch (cursor_mode = argument->unsignedinteger) {
	case CurMove:
		grabx = (int)round(cursor->x) - grabclient->geometry.x;
		graby = (int)round(cursor->y) - grabclient->geometry.y;
		wlr_cursor_set_xcursor(cursor, cursor_manager, "all-scroll");
		break;
	case CurResize:
		/* Doesn't work for X11 output - the next absolute motion event
		 * returns the cursor to where it started */
		wlr_cursor_warp_closest(cursor, NULL,
				grabclient->geometry.x + grabclient->geometry.width,
				grabclient->geometry.y + grabclient->geometry.height);
		wlr_cursor_set_xcursor(cursor, cursor_manager, "se-resize");
		break;
	}
}

void
pointerfocus(Client *client, struct wlr_surface *surface, double surfacex, double surfacey,
		uint32_t time)
{
	struct timespec now;

	/* the pointer passing over a window takes no keyboard from a layer; a click does */
	if (surface != seat->pointer_state.focused_surface &&
			followsmouse && time && client && !client_is_unmanaged(client)
			&& toplevel_from_wlr_surface(seat->keyboard_state.focused_surface, NULL, NULL) != LayerShell)
		focusclient(client);

	/* If surface is NULL, clear pointer focus */
	if (!surface) {
		wlr_seat_pointer_notify_clear_focus(seat);
		return;
	}

	if (!time) {
		clock_gettime(CLOCK_MONOTONIC, &now);
		time = now.tv_sec * 1000 + now.tv_nsec / 1000000;
	}

	/* Let the client know that the mouse cursor has entered one
	 * of its surfaces, and make keyboard focus follow if desired.
	 * wlroots makes this a no-op if surface is already focused */
	wlr_seat_pointer_notify_enter(seat, surface, surfacex, surfacey);
	wlr_seat_pointer_notify_motion(seat, time, surfacex, surfacey);
}

void
requeststartdrag(struct wl_listener *listener, void *data)
{
	struct wlr_seat_request_start_drag_event *event = data;

	if (wlr_seat_validate_pointer_grab_serial(seat, event->origin,
			event->serial))
		wlr_seat_start_pointer_drag(seat, event->drag, event->serial);
	else
		wlr_data_source_destroy(event->drag->source);
}

void
setcursor(struct wl_listener *listener, void *data)
{
	/* This event is raised by the seat when a client provides a cursor image */
	struct wlr_seat_pointer_request_set_cursor_event *event = data;
	/* If we're "grabbing" the cursor, don't use the client's image, we will
	 * restore it after "grabbing" sending a leave event, followed by a enter
	 * event, which will result in the client requesting set the cursor surface */
	if (cursor_mode != CurNormal && cursor_mode != CurPressed)
		return;
	/* This can be sent by any client, so we check to make sure this one
	 * actually has pointer focus first. If so, we can tell the cursor to
	 * use the provided surface as the cursor image. It will set the
	 * hardware cursor on the output that it's currently on and continue to
	 * do so as the cursor moves between outputs. */
	if (event->seat_client == seat->pointer_state.focused_client)
		wlr_cursor_set_surface(cursor, event->surface,
				event->hotspot_x, event->hotspot_y);
}

void
setcursorshape(struct wl_listener *listener, void *data)
{
	struct wlr_cursor_shape_manager_v1_request_set_shape_event *event = data;
	if (cursor_mode != CurNormal && cursor_mode != CurPressed)
		return;
	/* This can be sent by any client, so we check to make sure this one
	 * actually has pointer focus first. If so, we can tell the cursor to
	 * use the provided cursor shape. */
	if (event->seat_client == seat->pointer_state.focused_client)
		wlr_cursor_set_xcursor(cursor, cursor_manager,
				wlr_cursor_shape_v1_name(event->shape));
}

void
setpsel(struct wl_listener *listener, void *data)
{
	/* This event is raised by the seat when a client wants to set the selection,
	 * usually when the user copies something. wlroots allows compositors to
	 * ignore such requests if they so choose, but in dwl we always honor them
	 */
	struct wlr_seat_request_set_primary_selection_event *event = data;
	wlr_seat_set_primary_selection(seat, event->source, event->serial);
}

void
setsel(struct wl_listener *listener, void *data)
{
	/* This event is raised by the seat when a client wants to set the selection,
	 * usually when the user copies something. wlroots allows compositors to
	 * ignore such requests if they so choose, but in dwl we always honor them
	 */
	struct wlr_seat_request_set_selection_event *event = data;
	wlr_seat_set_selection(seat, event->source, event->serial);
}

void
startdrag(struct wl_listener *listener, void *data)
{
	struct wlr_drag *drag = data;
	if (!drag->icon)
		return;

	drag->icon->data = &wlr_scene_drag_icon_create(drag_icon, drag->icon)->node;
	LISTEN_STATIC(&drag->icon->events.destroy, destroydragicon);
}

void
virtualkeyboard(struct wl_listener *listener, void *data)
{
	struct wlr_virtual_keyboard_v1 *keyboard = data;
	/* virtual keyboards shouldn't share keyboard group */
	KeyboardGroup *group = createkeyboardgroup();
	/* Set the keymap to match the group keymap */
	wlr_keyboard_set_keymap(&keyboard->keyboard, group->wlr_group->keyboard.keymap);
	LISTEN(&keyboard->keyboard.base.events.destroy, &group->destroy, destroykeyboardgroup);

	/* Add the new keyboard to the group */
	wlr_keyboard_group_add_keyboard(group->wlr_group, &keyboard->keyboard);
}

void
virtualpointer(struct wl_listener *listener, void *data)
{
	struct wlr_virtual_pointer_v1_new_pointer_event *event = data;
	struct wlr_input_device *device = &event->new_pointer->pointer.base;

	wlr_cursor_attach_input_device(cursor, device);
	if (event->suggested_output)
		wlr_cursor_map_input_to_output(cursor, device, event->suggested_output);
}

void
xytonode(double layoutx, double layouty, struct wlr_surface **foundsurface,
		Client **foundclient, LayerSurface **foundlayer, double *nodex, double *nodey)
{
	struct wlr_scene_node *node, *ancestor;
	struct wlr_scene_surface *scenesurface;
	struct wlr_surface *surface = NULL;
	Client *client = NULL;
	LayerSurface *layersurface = NULL;
	int layer, lowest = locked ? LyrBlock : 0; /* nothing under a lock is found */

	for (layer = NUM_LAYERS - 1; !surface && layer >= lowest; layer--) {
		if (!(node = wlr_scene_node_at(&layers[layer]->node, layoutx, layouty, nodex, nodey)))
			continue;

		if (node->type == WLR_SCENE_NODE_BUFFER) {
			/* a buffer that is no surface is oranger's own, the tab row: nothing under it is found */
			if (!(scenesurface = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node))))
				break;
			surface = scenesurface->surface;
		} else if (layer == LyrBottom && !node->data) {
			break; /* a tray's color */
		}
		/* Walk the tree to find a node that knows the client */
		for (ancestor = node; ancestor && !client; ancestor = &ancestor->parent->node)
			client = ancestor->data;
		/* the walk ends one above the node that knew it; a LayerSurface starts with type, as a Client does */
		if (client && client->type == LayerShell) {
			layersurface = (LayerSurface *)client;
			client = NULL;
		}
	}

	if (foundsurface) *foundsurface = surface;
	if (foundclient) *foundclient = client;
	if (foundlayer) *foundlayer = layersurface;
}
