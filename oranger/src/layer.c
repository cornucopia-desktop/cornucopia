/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "client.h"

/* Map from ZWLR_LAYER_SHELL_* constants to Lyr* enum */
static const int layermap[] = { LyrBg, LyrBottom, LyrTop, LyrOverlay };

static void destroylayersurfacenotify(struct wl_listener *listener, void *data);
static void unmaplayersurfacenotify(struct wl_listener *listener, void *data);

static void
arrangelayer(Monitor *monitor, struct wl_list *list, struct wlr_box *usable_area, int exclusive)
{
	LayerSurface *layer;
	struct wlr_box full_area = monitor->geometry;

	wl_list_for_each(layer, list, link) {
		struct wlr_layer_surface_v1 *layer_surface = layer->layer_surface;

		if (!layer_surface->initialized || layer->slot)
			continue;

		if (exclusive != (layer_surface->current.exclusive_zone > 0))
			continue;

		wlr_scene_layer_surface_v1_configure(layer->scene_layer, &full_area, usable_area);
		wlr_scene_node_set_position(&layer->popups->node, layer->scene->node.x, layer->scene->node.y);
	}
}

void
arrangelayers(Monitor *monitor)
{
	int index;
	struct wlr_box usable_area = monitor->geometry;
	LayerSurface *layer;
	uint32_t layers_above_shell[] = {
		ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
		ZWLR_LAYER_SHELL_V1_LAYER_TOP,
	};
	if (!monitor->wlr_output->enabled)
		return;

	/* Arrange exclusive surfaces from top->bottom */
	for (index = 3; index >= 0; index--)
		arrangelayer(monitor, &monitor->layers[index], &usable_area, 1);

	if (!wlr_box_equal(&usable_area, &monitor->windowarea)) {
		monitor->windowarea = usable_area;
		arrange(monitor);
	}

	/* Arrange non-exlusive surfaces from top->bottom */
	for (index = 3; index >= 0; index--)
		arrangelayer(monitor, &monitor->layers[index], &usable_area, 0);

	/* Find the topmost layer that wants the keyboard for itself. on_demand waits for a click. */
	for (index = 0; index < (int)LENGTH(layers_above_shell); index++) {
		wl_list_for_each_reverse(layer, &monitor->layers[layers_above_shell[index]], link) {
			if (locked || !layer->mapped || layer->layer_surface->current.keyboard_interactive
					!= ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE)
				continue;
			/* Deactivate the focused client. */
			focusclient(NULL, 0);
			exclusive_focus = layer;
			client_notify_enter(layer->layer_surface->surface, wlr_seat_get_keyboard(seat));
			return;
		}
	}

	/* nothing above the shell wants the keyboard, so a layer surface that
	 * stopped asking lets go. exclusive_focus may also be an unmanaged Client. */
	if (exclusive_focus && *(unsigned int *)exclusive_focus == LayerShell
			&& ((LayerSurface *)exclusive_focus)->monitor == monitor) {
		exclusive_focus = NULL;
		/* focusclient() keeps a focused overlay, so clear it first */
		wlr_seat_keyboard_notify_clear_focus(seat);
		focusclient(focustop(selectedmonitor), 1);
	}
}

static void
commitlayersurfacenotify(struct wl_listener *listener, void *data)
{
	LayerSurface *layer = wl_container_of(listener, layer, surface_commit);
	struct wlr_layer_surface_v1 *layer_surface = layer->layer_surface;
	struct wlr_scene_tree *scene_layer = layers[layermap[layer_surface->current.layer]];
	struct wlr_layer_surface_v1_state old_state;

	if (layer->layer_surface->initial_commit) {
		client_set_scale(layer_surface->surface, layer->monitor->wlr_output->scale);

		/* Temporarily set the layer's current state to pending
		 * so that we can easily arrange it */
		old_state = layer->layer_surface->current;
		layer->layer_surface->current = layer->layer_surface->pending;
		arrangelayers(layer->monitor);
		layer->layer_surface->current = old_state;
		if (layer->slot)
			arrange(layer->monitor);
		return;
	}

	if (layer_surface->current.committed == 0 && layer->mapped == layer_surface->surface->mapped)
		return;
	layer->mapped = layer_surface->surface->mapped;

	if (scene_layer != layer->scene->node.parent) {
		wlr_scene_node_reparent(&layer->scene->node, scene_layer);
		wl_list_remove(&layer->link);
		wl_list_insert(&layer->monitor->layers[layer_surface->current.layer], &layer->link);
		wlr_scene_node_reparent(&layer->popups->node, (layer_surface->current.layer
				< ZWLR_LAYER_SHELL_V1_LAYER_TOP ? layers[LyrTop] : scene_layer));
	}

	arrangelayers(layer->monitor);
	if (layer->slot)
		arrange(layer->monitor);
}

/* An on_demand layer surface takes the keyboard when clicked or shown; the next window focus
 * takes it back. */
void
focuslayer(LayerSurface *layer)
{
	if (locked || !layer->mapped || layer->layer_surface->current.keyboard_interactive
			== ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE)
		return;
	client_notify_enter(layer->layer_surface->surface, wlr_seat_get_keyboard(seat));
}

void
createlayersurface(struct wl_listener *listener, void *data)
{
	struct wlr_layer_surface_v1 *layer_surface = data;
	LayerSurface *layer;
	struct wlr_surface *surface = layer_surface->surface;
	struct wlr_scene_tree *scene_layer = layers[layermap[layer_surface->pending.layer]];

	if (!layer_surface->output
			&& !(layer_surface->output = selectedmonitor ? selectedmonitor->wlr_output : NULL)) {
		wlr_layer_surface_v1_destroy(layer_surface);
		return;
	}

	layer = layer_surface->data = ecalloc(1, sizeof(*layer));
	layer->type = LayerShell;
	LISTEN(&surface->events.commit, &layer->surface_commit, commitlayersurfacenotify);
	LISTEN(&surface->events.unmap, &layer->unmap, unmaplayersurfacenotify);
	LISTEN(&layer_surface->events.destroy, &layer->destroy, destroylayersurfacenotify);

	layer->layer_surface = layer_surface;
	layer->monitor = layer_surface->output->data;
	layer->scene_layer = wlr_scene_layer_surface_v1_create(scene_layer, layer_surface);
	layer->scene = layer->scene_layer->tree;
	layer->popups = surface->data = wlr_scene_tree_create(layer_surface->current.layer
			< ZWLR_LAYER_SHELL_V1_LAYER_TOP ? layers[LyrTop] : scene_layer);
	layer->scene->node.data = layer->popups->node.data = layer;

	wl_list_insert(&layer->monitor->layers[layer_surface->pending.layer],&layer->link);
	wlr_surface_send_enter(surface, layer_surface->output);
	slot_claim_layer(layer);
}

static void
destroylayersurfacenotify(struct wl_listener *listener, void *data)
{
	LayerSurface *layer = wl_container_of(listener, layer, destroy);

	slot_release_layer(layer);
	wl_list_remove(&layer->link);
	wl_list_remove(&layer->destroy.link);
	wl_list_remove(&layer->unmap.link);
	wl_list_remove(&layer->surface_commit.link);
	wlr_scene_node_destroy(&layer->scene->node);
	wlr_scene_node_destroy(&layer->popups->node);
	free(layer);
}

static void
unmaplayersurfacenotify(struct wl_listener *listener, void *data)
{
	LayerSurface *layer = wl_container_of(listener, layer, unmap);

	layer->mapped = 0;
	wlr_scene_node_set_enabled(&layer->scene->node, 0);
	if (layer == exclusive_focus)
		exclusive_focus = NULL;
	if (layer->layer_surface->output && (layer->monitor = layer->layer_surface->output->data))
		arrangelayers(layer->monitor);
	if (layer->layer_surface->surface == seat->keyboard_state.focused_surface)
		focusclient(focustop(selectedmonitor), 1);
	motionnotify(0, NULL, 0, 0, 0, 0);
}
