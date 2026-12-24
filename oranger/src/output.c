/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static void cleanupmon(struct wl_listener *listener, void *data);
static void closemon(Monitor *monitor);
static void outputmgrapplyortest(struct wlr_output_configuration_v1 *configuration, int test);
static void rendermon(struct wl_listener *listener, void *data);
static void requestmonstate(struct wl_listener *listener, void *data);
static int comparepositions(const void *first, const void *second);
static uint32_t lowestfreetag(Monitor *monitor);
static void setformstate(Monitor *monitor, const MonitorForm *form, struct wlr_output_state *state);
static uint32_t lowesttag(uint32_t tags);
static int tagelsewhere(Monitor *monitor, uint32_t tag);
static int tagindex(uint32_t tag);
static void takesize(Monitor *monitor, const MonitorForm *form);
static void takeuptags(Monitor *monitor);

/* the output each tag lived on before it was evacuated; sway's workspace output priority */
static char tagoutput[TAGCOUNT][64];

void
cleanupmon(struct wl_listener *listener, void *data)
{
	Monitor *monitor = wl_container_of(listener, monitor, destroy);
	LayerSurface *layer, *nextlayer;
	size_t index;

	/* m->layers[i] are intentionally not unlinked */
	for (index = 0; index < LENGTH(monitor->layers); index++) {
		wl_list_for_each_safe(layer, nextlayer, &monitor->layers[index], link)
			wlr_layer_surface_v1_destroy(layer->layer_surface);
	}

	wl_list_remove(&monitor->destroy.link);
	wl_list_remove(&monitor->frame.link);
	wl_list_remove(&monitor->link);
	wl_list_remove(&monitor->request_state.link);
	if (monitor->lock_surface)
		destroylocksurface(&monitor->destroy_lock_surface, NULL);
	monitor->wlr_output->data = NULL;
	wlr_output_layout_remove(output_layout, monitor->wlr_output);
	wlr_scene_output_destroy(monitor->scene_output);
	wlr_scene_node_destroy(&monitor->tabrowbuffer->node);
	wlr_scene_node_destroy(&monitor->lockbuffer->node);
	wlr_scene_node_destroy(&monitor->trays[TrayLeft].pane.tree->node);
	wlr_scene_node_destroy(&monitor->trays[TrayRight].pane.tree->node);
	destroywallpaper(monitor);
	wlr_color_transform_unref(monitor->color);
	closefont(monitor);

	closemon(monitor);
	free(monitor);
}

void
closemon(Monitor *monitor)
{
	/* update selmon if needed and
	 * move closed monitor's clients to the focused one */
	Client *client;
	int index = 0, monitorcount = wl_list_length(&monitors);
	if (!monitorcount) {
		selectedmonitor = NULL;
	} else if (monitor == selectedmonitor) {
		do /* don't switch to disabled mons */
			selectedmonitor = wl_container_of(monitors.next, selectedmonitor, link);
		while (!selectedmonitor->wlr_output->enabled && index++ < monitorcount);

		if (!selectedmonitor->wlr_output->enabled)
			selectedmonitor = NULL;
	}

	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor)
			continue;
		/* sway's output_evacuate: the tag remembers where it lived */
		if (!tagoutput[tagindex(client->tag)][0])
			snprintf(tagoutput[tagindex(client->tag)], sizeof(tagoutput[0]), "%s", monitor->wlr_output->name);
		setmon(client, selectedmonitor, client->tag);
	}
	focusclient(focustop(selectedmonitor));
	printstatus();
}

void
createmon(struct wl_listener *listener, void *data)
{
	/* This event is raised by the backend when a new output (aka a display or
	 * monitor) becomes available. */
	struct wlr_output *wlr_output = data;
	size_t index;
	struct wlr_output_state state;
	MonitorForm form;
	Monitor *monitor;

	if (!wlr_output_init_render(wlr_output, allocator, renderer))
		return;

	monitor = wlr_output->data = ecalloc(1, sizeof(*monitor));
	monitor->wlr_output = wlr_output;
	monitor->dim = 100;

	for (index = 0; index < LENGTH(monitor->layers); index++)
		wl_list_init(&monitor->layers[index]);

	wlr_output_state_init(&state);
	monitorform(wlr_output, &form);
	monitor->assignedtags = form.tags;
	takesize(monitor, &form);
	monitor->tag = lowestfreetag(monitor);
	setformstate(monitor, &form, &state);

	/* Set up event listeners */
	LISTEN(&wlr_output->events.frame, &monitor->frame, rendermon);
	LISTEN(&wlr_output->events.destroy, &monitor->destroy, cleanupmon);
	LISTEN(&wlr_output->events.request_state, &monitor->request_state, requestmonstate);

	wlr_output_state_set_enabled(&state, 1);
	wlr_output_commit_state(wlr_output, &state);
	wlr_output_state_finish(&state);
	recolor(monitor);

	wl_list_insert(&monitors, &monitor->link);
	printstatus();

	/* updatemons() will resize and set correct position */
	monitor->tabrowbuffer = wlr_scene_buffer_create(layers[LyrBottom], NULL);
	monitor->lockbuffer = wlr_scene_buffer_create(layers[LyrBlock], NULL);
	monitor->trays[TrayLeft].pane = createpane(layers[LyrBottom]);
	monitor->trays[TrayRight].pane = createpane(layers[LyrBottom]);
	createwallpaper(monitor);

	/* Adds this to the output layout in the order it was configured.
	 *
	 * The output layout utility automatically adds a wl_output global to the
	 * display, which Wayland clients can see to find out information about the
	 * output (such as DPI, scale factor, manufacturer, etc).
	 */
	monitor->scene_output = wlr_scene_output_create(scene, wlr_output);
	if (form.hasposition)
		wlr_output_layout_add(output_layout, wlr_output, form.x, form.y);
	else
		wlr_output_layout_add_auto(output_layout, wlr_output);
}

int
comparepositions(const void *first, const void *second)
{
	const Monitor *one = *(Monitor *const *)first, *other = *(Monitor *const *)second;
	if (one->geometry.x != other->geometry.x)
		return one->geometry.x < other->geometry.x ? -1 : 1;
	return one->geometry.y < other->geometry.y ? -1 : one->geometry.y > other->geometry.y;
}

/* what the monitor has already, left out, so a reload that changes nothing is no modeset */
static void
dropunchanged(struct wlr_output *output, struct wlr_output_state *state)
{
	if (state->committed & WLR_OUTPUT_STATE_SCALE && state->scale == output->scale)
		state->committed &= ~WLR_OUTPUT_STATE_SCALE;
	if (state->committed & WLR_OUTPUT_STATE_TRANSFORM && state->transform == output->transform)
		state->committed &= ~WLR_OUTPUT_STATE_TRANSFORM;
	if (state->committed & WLR_OUTPUT_STATE_MODE && (state->mode_type == WLR_OUTPUT_STATE_MODE_FIXED
			? state->mode == output->current_mode
			: state->custom_mode.width == output->width && state->custom_mode.height == output->height
				&& (!state->custom_mode.refresh || state->custom_mode.refresh == output->refresh)))
		state->committed &= ~WLR_OUTPUT_STATE_MODE;
}

/* :reload. A monitor whose forms give no :scale, :mode or :transform keeps those, and one whose
 * forms give no :x :y keeps its place, as kanshi or wlr-randr may have set them. */
void
configuremonitors(void)
{
	struct wlr_output_layout_output *place;
	struct wlr_output_state state;
	MonitorForm form;
	Monitor *monitor;

	wl_list_for_each(monitor, &monitors, link) {
		monitor->assignedtags = 0;
		monitor->hasmm = 0;
		if (!monitorform(monitor->wlr_output, &form))
			continue;
		monitor->assignedtags = form.tags;
		takesize(monitor, &form);
		if (!monitor->wlr_output->enabled)
			continue;
		if (form.hasscale || form.hasmode || form.hastransform) {
			wlr_output_state_init(&state);
			setformstate(monitor, &form, &state);
			dropunchanged(monitor->wlr_output, &state);
			if (state.committed)
				wlr_output_commit_state(monitor->wlr_output, &state);
			wlr_output_state_finish(&state);
		}
		/* adding one to the layout runs updatemons, even where it is already */
		place = wlr_output_layout_get(output_layout, monitor->wlr_output);
		if (form.hasposition && (!place || place->auto_configured || place->x != form.x || place->y != form.y))
			wlr_output_layout_add(output_layout, monitor->wlr_output, form.x, form.y);
	}
	updatemons(NULL, NULL);
}

Monitor *
dirtomon(enum wlr_direction direction)
{
	struct wlr_output *next;
	if (!wlr_output_layout_get(output_layout, selectedmonitor->wlr_output))
		return selectedmonitor;
	if ((next = wlr_output_layout_adjacent_output(output_layout,
			direction, selectedmonitor->wlr_output, selectedmonitor->geometry.x, selectedmonitor->geometry.y)))
		return next->data;
	if ((next = wlr_output_layout_farthest_output(output_layout,
			direction ^ (WLR_DIRECTION_LEFT|WLR_DIRECTION_RIGHT),
			selectedmonitor->wlr_output, selectedmonitor->geometry.x, selectedmonitor->geometry.y)))
		return next->data;
	return selectedmonitor;
}

void
outputmgrapply(struct wl_listener *listener, void *data)
{
	struct wlr_output_configuration_v1 *configuration = data;
	outputmgrapplyortest(configuration, 0);
}

void
outputmgrapplyortest(struct wlr_output_configuration_v1 *configuration, int test)
{
	/*
	 * Called when a client such as wlr-randr requests a change in output
	 * configuration. This is only one way that the layout can be changed,
	 * so any Monitor information should be updated by updatemons() after an
	 * output_layout.change event, not here.
	 */
	struct wlr_output_configuration_head_v1 *configuration_head;
	int success = 1;

	wl_list_for_each(configuration_head, &configuration->heads, link) {
		struct wlr_output *wlr_output = configuration_head->state.output;
		Monitor *monitor = wlr_output->data;
		struct wlr_output_state state;

		/* Ensure displays previously disabled by wlr-output-power-management-v1
		 * are properly handled*/
		monitor->asleep = 0;

		wlr_output_state_init(&state);
		wlr_output_state_set_enabled(&state, configuration_head->state.enabled);
		if (!configuration_head->state.enabled)
			goto apply_or_test;

		if (configuration_head->state.mode)
			wlr_output_state_set_mode(&state, configuration_head->state.mode);
		else
			wlr_output_state_set_custom_mode(&state,
					configuration_head->state.custom_mode.width,
					configuration_head->state.custom_mode.height,
					configuration_head->state.custom_mode.refresh);

		wlr_output_state_set_transform(&state, configuration_head->state.transform);
		wlr_output_state_set_scale(&state, configuration_head->state.scale);
		wlr_output_state_set_adaptive_sync_enabled(&state,
				configuration_head->state.adaptive_sync_enabled);

apply_or_test:
		success &= test ? wlr_output_test_state(wlr_output, &state)
				: wlr_output_commit_state(wlr_output, &state);

		/* Don't move monitors if position wouldn't change. This avoids
		 * wlroots marking the output as manually configured.
		 * wlr_output_layout_add does not like disabled outputs */
		if (!test && wlr_output->enabled && (monitor->geometry.x != configuration_head->state.x || monitor->geometry.y != configuration_head->state.y))
			wlr_output_layout_add(output_layout, wlr_output,
					configuration_head->state.x, configuration_head->state.y);

		wlr_output_state_finish(&state);
	}

	if (success)
		wlr_output_configuration_v1_send_succeeded(configuration);
	else
		wlr_output_configuration_v1_send_failed(configuration);
	wlr_output_configuration_v1_destroy(configuration);

	/* https://codeberg.org/dwl/dwl/issues/577 */
	updatemons(NULL, NULL);
}

void
outputmgrtest(struct wl_listener *listener, void *data)
{
	struct wlr_output_configuration_v1 *configuration = data;
	outputmgrapplyortest(configuration, 1);
}

void
powermgrsetmode(struct wl_listener *listener, void *data)
{
	struct wlr_output_power_v1_set_mode_event *event = data;
	struct wlr_output_state state = {0};
	Monitor *monitor = event->output->data;

	if (!monitor)
		return;

	wlr_output_state_set_enabled(&state, event->mode);
	wlr_output_commit_state(monitor->wlr_output, &state);

	monitor->asleep = !event->mode;
	updatemons(NULL, NULL);
}

void
rendermon(struct wl_listener *listener, void *data)
{
	/* This function is called every time an output is ready to display a frame,
	 * generally at the output's refresh rate (e.g. 60Hz). */
	Monitor *monitor = wl_container_of(listener, monitor, frame);
	Client *client;
	struct wlr_output_state pending;
	struct wlr_scene_output_state_options options = {0};
	struct timespec now;

	wlr_output_state_init(&pending);
	drawtrays(monitor);

	/* Render if no XDG clients have an outstanding resize and are visible on
	 * this monitor. A lock waits for none. */
	wl_list_for_each(client, &clients, link) {
		if (!locked && client->resize && !client_get_parent(client) && client_is_rendered_on_mon(client, monitor) && !client_is_stopped(client))
			goto skip;
	}

	if (!wlr_scene_output_needs_frame(monitor->scene_output)) {
		lockframe(monitor);
		goto skip;
	}
	options.color_transform = rendercolor(monitor);
	if (wlr_scene_output_build_state(monitor->scene_output, &pending, &options)) {
		setgamma(monitor, &pending);
		if (wlr_output_commit_state(monitor->wlr_output, &pending))
			lockframe(monitor);
	}

skip:
	/* Let clients know a frame has been rendered */
	clock_gettime(CLOCK_MONOTONIC, &now);
	wlr_scene_output_send_frame_done(monitor->scene_output, &now);
	wlr_output_state_finish(&pending);
}

void
requestmonstate(struct wl_listener *listener, void *data)
{
	struct wlr_output_event_request_state *event = data;
	wlr_output_commit_state(event->output, event->state);
	updatemons(NULL, NULL);
}

/* sway's workspace_next_name: the monitor's own :tags first, then the lowest tag that
 * shows nowhere else, has no windows elsewhere and is assigned to no other monitor here.
 * With all nine in use, the monitor keeps what it has. */
uint32_t
lowestfreetag(Monitor *monitor)
{
	Monitor *other;
	uint32_t assignedelsewhere = 0, tag;
	int index;

	wl_list_for_each(other, &monitors, link) {
		if (other != monitor && other->wlr_output->enabled)
			assignedelsewhere |= other->assignedtags;
	}
	for (index = 0; index < TAGCOUNT; index++) {
		tag = 1u << index;
		if ((monitor->assignedtags & tag) && !tagelsewhere(monitor, tag))
			return tag;
	}
	for (index = 0; index < TAGCOUNT; index++) {
		tag = 1u << index;
		if (!(assignedelsewhere & tag) && !tagelsewhere(monitor, tag))
			return tag;
	}
	return monitor->tag;
}

/* At start, with no :tags anywhere, the monitors take tags 1, 2, ... left to right. */
void
ordertags(void)
{
	Monitor *monitor, **ordered;
	int count = 0, index;

	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->assignedtags)
			return;
		count += monitor->wlr_output->enabled;
	}
	ordered = ecalloc((size_t)count, sizeof(*ordered));
	index = 0;
	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled)
			ordered[index++] = monitor;
	}
	qsort(ordered, (size_t)count, sizeof(*ordered), comparepositions);
	for (index = 0; index < count && index < TAGCOUNT; index++)
		ordered[index]->tag = 1u << index;
	free(ordered);
	printstatus();
}

/* the form's :mm; a monitor with neither it nor its own size gets tray items two cells wide */
static void
takesize(Monitor *monitor, const MonitorForm *form)
{
	monitor->hasmm = form->hasmm;
	monitor->mm = form->mm;
	if (!monitor->hasmm && monitor->wlr_output->phys_width <= 0)
		fprintf(stderr, "oranger: %s gives no size, so its tray items are two cells wide; "
				"(monitor :mm WIDTH) gives one\n", monitor->wlr_output->name);
}

/* the scale, transform and mode the monitor's forms give: sway's, the highest refresh
 * when the mode names none, and a custom mode when the monitor lists no such one */
void
setformstate(Monitor *monitor, const MonitorForm *form, struct wlr_output_state *state)
{
	struct wlr_output_mode *mode, *chosen = NULL;

	wlr_output_state_set_scale(state, form->hasscale ? form->scale : 1);
	wlr_output_state_set_transform(state, form->hastransform ? form->transform : WL_OUTPUT_TRANSFORM_NORMAL);
	if (!form->hasmode) {
		wlr_output_state_set_mode(state, wlr_output_preferred_mode(monitor->wlr_output));
		return;
	}
	wl_list_for_each(mode, &monitor->wlr_output->modes, link) {
		if (mode->width != form->width || mode->height != form->height)
			continue;
		if (!chosen || (form->hasrefresh
				? abs(mode->refresh - form->refresh) < abs(chosen->refresh - form->refresh)
				: mode->refresh > chosen->refresh))
			chosen = mode;
	}
	if (chosen)
		wlr_output_state_set_mode(state, chosen);
	else
		wlr_output_state_set_custom_mode(state, form->width, form->height, form->hasrefresh ? form->refresh : 0);
}

uint32_t
lowesttag(uint32_t tags)
{
	int index;

	for (index = 0; index < TAGCOUNT; index++) {
		if (tags & 1u << index)
			return 1u << index;
	}
	return 0;
}

/* True when another enabled monitor shows the tag or holds its windows. */
int
tagelsewhere(Monitor *monitor, uint32_t tag)
{
	Monitor *other;
	Client *client;

	wl_list_for_each(other, &monitors, link) {
		if (other != monitor && other->wlr_output->enabled && other->tag == tag)
			return 1;
	}
	wl_list_for_each(client, &clients, link) {
		if (client->tag == tag && client->monitor && client->monitor != monitor)
			return 1;
	}
	return 0;
}

int
tagindex(uint32_t tag)
{
	int index;

	for (index = 0; index < TAGCOUNT; index++) {
		if (tag == 1u << index)
			return index;
	}
	return 0;
}

/* sway's restore_workspaces: the tags that lived here, and its :tags that live
 * elsewhere, come back, and the monitor shows the lowest of them. A monitor whose
 * tag lives elsewhere takes a free one. */
void
takeuptags(Monitor *monitor)
{
	Monitor *other;
	Client *client;
	uint32_t restored = 0, tag;
	int index;

	for (index = 0; index < TAGCOUNT; index++) {
		tag = 1u << index;
		if (!strcmp(tagoutput[index], monitor->wlr_output->name))
			tagoutput[index][0] = '\0';
		else if (!(monitor->assignedtags & tag) || !tagelsewhere(monitor, tag))
			continue;
		restored |= tag;
		wl_list_for_each(client, &clients, link) {
			if (client->tag == tag && client->monitor != monitor)
				setmon(client, monitor, tag);
		}
		monitor->tag = tag;   /* so no other monitor takes it back below */
		wl_list_for_each(other, &monitors, link) {
			if (other != monitor && other->tag == tag)
				other->tag = lowestfreetag(other);
		}
	}
	if (restored)
		monitor->tag = lowesttag(restored);
	else if (tagelsewhere(monitor, monitor->tag))
		monitor->tag = lowestfreetag(monitor);
}

void
updatemons(struct wl_listener *listener, void *data)
{
	/*
	 * Called whenever the output layout changes: adding or removing a
	 * monitor, changing an output's mode or position, etc. This is where
	 * the change officially happens and we update geometry, window
	 * positions, focus, and the stored configuration in wlroots'
	 * output-manager implementation.
	 */
	struct wlr_output_configuration_v1 *configuration
			= wlr_output_configuration_v1_create();
	Client *client;
	struct wlr_output_configuration_head_v1 *configuration_head;
	Monitor *monitor;

	/* First remove from the layout the disabled monitors */
	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled || monitor->asleep)
			continue;
		configuration_head = wlr_output_configuration_head_v1_create(configuration, monitor->wlr_output);
		configuration_head->state.enabled = 0;
		/* Remove this output from the layout to avoid cursor enter inside it */
		wlr_output_layout_remove(output_layout, monitor->wlr_output);
		closemon(monitor);
		monitor->geometry = monitor->windowarea = (struct wlr_box){0};
	}
	/* Insert outputs that need to */
	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled
				&& !wlr_output_layout_get(output_layout, monitor->wlr_output))
			wlr_output_layout_add_auto(output_layout, monitor->wlr_output);
	}

	/* Now that we update the output layout we can get its box */
	wlr_output_layout_get_box(output_layout, NULL, &screengeometry);

	wlr_scene_node_set_position(&root_background->node, screengeometry.x, screengeometry.y);
	wlr_scene_rect_set_size(root_background, screengeometry.width, screengeometry.height);

	/* Make sure the clients are hidden when dwl is locked */
	wlr_scene_node_set_position(&locked_background->node, screengeometry.x, screengeometry.y);
	wlr_scene_rect_set_size(locked_background, screengeometry.width, screengeometry.height);

	wl_list_for_each(monitor, &monitors, link) {
		if (!monitor->wlr_output->enabled)
			continue;
		configuration_head = wlr_output_configuration_head_v1_create(configuration, monitor->wlr_output);

		/* Get the effective monitor geometry to use for surfaces */
		wlr_output_layout_get_box(output_layout, monitor->wlr_output, &monitor->geometry);
		monitor->windowarea = monitor->geometry;
		wlr_scene_output_set_position(monitor->scene_output, monitor->geometry.x, monitor->geometry.y);

		if (monitor->lock_surface) {
			struct wlr_scene_tree *scene_tree = monitor->lock_surface->surface->data;
			wlr_scene_node_set_position(&scene_tree->node, monitor->geometry.x, monitor->geometry.y);
			wlr_session_lock_surface_v1_configure(monitor->lock_surface, monitor->geometry.width, monitor->geometry.height);
		}

		/* Calculate the effective monitor geometry to use for clients */
		arrangelayers(monitor);
		/* Don't move clients to the left output when plugging monitors */
		arrange(monitor);
		/* make sure fullscreen clients have the right size */
		if ((client = focustop(monitor)) && client->isfullscreen)
			resize(client, monitor->geometry);

		configuration_head->state.x = monitor->geometry.x;
		configuration_head->state.y = monitor->geometry.y;

		if (!selectedmonitor) {
			selectedmonitor = monitor;
		}
	}

	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled)
			takeuptags(monitor);
		placewallpaper(monitor);
		drawlock(monitor);
	}

	if (selectedmonitor && selectedmonitor->wlr_output->enabled) {
		wl_list_for_each(client, &clients, link) {
			if (!client->monitor && client_surface(client)->mapped)
				setmon(client, selectedmonitor, client->tag);
		}
		focusclient(focustop(selectedmonitor));
		if (selectedmonitor->lock_surface) {
			client_notify_enter(selectedmonitor->lock_surface->surface,
					wlr_seat_get_keyboard(seat));
			client_activate_surface(selectedmonitor->lock_surface->surface, 1);
		}
	}

	/* FIXME: figure out why the cursor image is at 0,0 after turning all
	 * the monitors on.
	 * Move the cursor image where it used to be. It does not generate a
	 * wl_pointer.motion event for the clients, it's only the image what it's
	 * at the wrong position after all. */
	wlr_cursor_move(cursor, NULL, 0, 0);

	wlr_output_manager_v1_set_configuration(output_manager, configuration);
	listmonitors();
}

Monitor *
xytomon(double layoutx, double layouty)
{
	struct wlr_output *output = wlr_output_layout_output_at(output_layout, layoutx, layouty);
	return output ? output->data : NULL;
}
