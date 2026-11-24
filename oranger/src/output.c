/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static void cleanupmon(struct wl_listener *listener, void *data);
static void closemon(Monitor *monitor);
static void outputmgrapplyortest(struct wlr_output_configuration_v1 *configuration, int test);
static void rendermon(struct wl_listener *listener, void *data);
static void requestmonstate(struct wl_listener *listener, void *data);
static uint32_t lowestfreetag(Monitor *monitor);
static uint32_t lowesttag(uint32_t tags);
static int tagelsewhere(Monitor *monitor, uint32_t tag);
static int tagindex(uint32_t tag);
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

	closemon(monitor);
	wlr_scene_node_destroy(&monitor->fullscreen_background->node);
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
		if (client->isfloating && client->geometry.x > monitor->geometry.width)
			resize(client, (struct wlr_box){.x = client->geometry.x - monitor->windowarea.width, .y = client->geometry.y,
					.width = client->geometry.width, .height = client->geometry.height}, 0);
		if (client->monitor != monitor)
			continue;
		/* sway's output_evacuate: the tag remembers where it lived */
		if (!tagoutput[tagindex(client->tag)][0])
			snprintf(tagoutput[tagindex(client->tag)], sizeof(tagoutput[0]), "%s", monitor->wlr_output->name);
		setmon(client, selectedmonitor, client->tag);
	}
	focusclient(focustop(selectedmonitor), 1);
	printstatus();
}

void
createmon(struct wl_listener *listener, void *data)
{
	/* This event is raised by the backend when a new output (aka a display or
	 * monitor) becomes available. */
	struct wlr_output *wlr_output = data;
	const MonitorRule *rule;
	size_t index;
	struct wlr_output_state state;
	Monitor *monitor;

	if (!wlr_output_init_render(wlr_output, allocator, renderer))
		return;

	monitor = wlr_output->data = ecalloc(1, sizeof(*monitor));
	monitor->wlr_output = wlr_output;

	for (index = 0; index < LENGTH(monitor->layers); index++)
		wl_list_init(&monitor->layers[index]);

	wlr_output_state_init(&state);
	/* Initialize monitor state using configured rules */
	monitor->tag = lowestfreetag(monitor);
	/* (hole monitor-forms :tags oranger :needs oranger-forms-config) (monitor :match ... :x :y :scale :mode) forms replace monitorrules (decision 16). */
	for (rule = monitorrules; rule < monitorrules + monitorrulecount; rule++) {
		if (!rule->name || strstr(wlr_output->name, rule->name)) {
			monitor->geometry.x = rule->x;
			monitor->geometry.y = rule->y;
			monitor->masterfactor = rule->masterfactor;
			monitor->mastercount = rule->mastercount;
			monitor->layout[0] = rule->layout;
			monitor->layout[1] = &layouts[layoutcount > 1 && rule->layout != &layouts[1]];
			strncpy(monitor->layoutsymbol, monitor->layout[monitor->selectedlayout]->symbol, LENGTH(monitor->layoutsymbol));
			wlr_output_state_set_scale(&state, rule->scale);
			wlr_output_state_set_transform(&state, rule->transform);
			break;
		}
	}

	/* The mode is a tuple of (width, height, refresh rate), and each
	 * monitor supports only a specific set of modes. We just pick the
	 * monitor's preferred mode; a more sophisticated compositor would let
	 * the user configure it. */
	wlr_output_state_set_mode(&state, wlr_output_preferred_mode(wlr_output));

	/* Set up event listeners */
	LISTEN(&wlr_output->events.frame, &monitor->frame, rendermon);
	LISTEN(&wlr_output->events.destroy, &monitor->destroy, cleanupmon);
	LISTEN(&wlr_output->events.request_state, &monitor->request_state, requestmonstate);

	wlr_output_state_set_enabled(&state, 1);
	wlr_output_commit_state(wlr_output, &state);
	wlr_output_state_finish(&state);

	wl_list_insert(&monitors, &monitor->link);
	printstatus();

	/* The xdg-protocol specifies:
	 *
	 * If the fullscreened surface is not opaque, the compositor must make
	 * sure that other screen content not part of the same surface tree (made
	 * up of subsurfaces, popups or similarly coupled surfaces) are not
	 * visible below the fullscreened surface.
	 *
	 */
	/* updatemons() will resize and set correct position */
	monitor->fullscreen_background = wlr_scene_rect_create(layers[LyrFS], 0, 0, fullscreen_background);
	wlr_scene_node_set_enabled(&monitor->fullscreen_background->node, 0);

	/* Adds this to the output layout in the order it was configured.
	 *
	 * The output layout utility automatically adds a wl_output global to the
	 * display, which Wayland clients can see to find out information about the
	 * output (such as DPI, scale factor, manufacturer, etc).
	 */
	monitor->scene_output = wlr_scene_output_create(scene, wlr_output);
	if (monitor->geometry.x == -1 && monitor->geometry.y == -1)
		wlr_output_layout_add_auto(output_layout, wlr_output);
	else
		wlr_output_layout_add(output_layout, wlr_output, monitor->geometry.x, monitor->geometry.y);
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

	monitor->gamma_table_changed = 1; /* Reapply gamma LUT when re-enabling the ouput */
	wlr_output_state_set_enabled(&state, event->mode);
	wlr_output_commit_state(monitor->wlr_output, &state);

	monitor->asleep = !event->mode;
	updatemons(NULL, NULL);
}

/* (hole oranger-tab-row :tags oranger :needs (oranger-tabs oranger-forms-config)) no tab row; icon and title per tab in sc2 font.c glyph boxes, in the scheme colors (decision 10). */
void
rendermon(struct wl_listener *listener, void *data)
{
	/* This function is called every time an output is ready to display a frame,
	 * generally at the output's refresh rate (e.g. 60Hz). */
	Monitor *monitor = wl_container_of(listener, monitor, frame);
	Client *client;
	struct wlr_output_state pending = {0};
	struct timespec now;

	/* Render if no XDG clients have an outstanding resize and are visible on
	 * this monitor. */
	wl_list_for_each(client, &clients, link) {
		if (client->resize && !client->isfloating && client_is_rendered_on_mon(client, monitor) && !client_is_stopped(client))
			goto skip;
	}

	wlr_scene_output_commit(monitor->scene_output, NULL);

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

/* (hole tag-assignment :tags oranger :needs oranger-forms-config) a new monitor takes the lowest free tag; (tag N :monitor ...) forms should come first, and at start the monitors should take tags left to right by position (decision 16). */
/* sway's workspace_next_name: the lowest tag that shows nowhere else and has no
 * windows elsewhere. With all nine in use, the monitor keeps what it has. */
uint32_t
lowestfreetag(Monitor *monitor)
{
	int index;

	for (index = 0; index < TAGCOUNT; index++) {
		if (!tagelsewhere(monitor, 1u << index))
			return 1u << index;
	}
	return monitor->tag;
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

/* sway's restore_workspaces: the tags that lived here come back, and the monitor
 * shows the lowest of them. A monitor whose tag lives elsewhere takes a free one. */
void
takeuptags(Monitor *monitor)
{
	Monitor *other;
	Client *client;
	uint32_t restored = 0, tag;
	int index;

	for (index = 0; index < TAGCOUNT; index++) {
		if (strcmp(tagoutput[index], monitor->wlr_output->name) != 0)
			continue;
		tagoutput[index][0] = '\0';
		tag = 1u << index;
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

		wlr_scene_node_set_position(&monitor->fullscreen_background->node, monitor->geometry.x, monitor->geometry.y);
		wlr_scene_rect_set_size(monitor->fullscreen_background, monitor->geometry.width, monitor->geometry.height);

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
			resize(client, monitor->geometry, 0);

		/* Try to re-set the gamma LUT when updating monitors,
		 * it's only really needed when enabling a disabled output, but meh. */
		monitor->gamma_table_changed = 1;

		configuration_head->state.x = monitor->geometry.x;
		configuration_head->state.y = monitor->geometry.y;

		if (!selectedmonitor) {
			selectedmonitor = monitor;
		}
	}

	wl_list_for_each(monitor, &monitors, link) {
		if (monitor->wlr_output->enabled)
			takeuptags(monitor);
	}

	if (selectedmonitor && selectedmonitor->wlr_output->enabled) {
		wl_list_for_each(client, &clients, link) {
			if (!client->monitor && client_surface(client)->mapped)
				setmon(client, selectedmonitor, client->tag);
		}
		focusclient(focustop(selectedmonitor), 1);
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
}

Monitor *
xytomon(double layoutx, double layouty)
{
	struct wlr_output *output = wlr_output_layout_output_at(output_layout, layoutx, layouty);
	return output ? output->data : NULL;
}
