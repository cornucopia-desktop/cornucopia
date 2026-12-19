/* See LICENSE file for copyright and license details. */
#include <fnmatch.h>
#include "oranger.h"

static void arrangelayer(Monitor *monitor, struct wl_list *list,
		struct wlr_box *usable_area, int exclusive, LayerSurface *const apps[2]);
static void commitlayersurfacenotify(struct wl_listener *listener, void *data);
static void destroylayersurfacenotify(struct wl_listener *listener, void *data);
static void setlayerborder(LayerSurface *layer);
static void unmaplayersurfacenotify(struct wl_listener *listener, void *data);

/* Map from ZWLR_LAYER_SHELL_* constants to Lyr* enum */
static const int layermap[] = { LyrBg, LyrBottom, LyrTop, LyrOverlay };

/* the first layer surface on the monitor whose namespace a side's :holds matches, not one the other side took */
static LayerSurface *
sideapp(Monitor *monitor, int side, const LayerSurface *taken)
{
	LayerSurface *layer;
	int index;

	if (sideforms[side].holds != HoldsApp)
		return NULL;
	for (index = 0; index < (int)LENGTH(monitor->layers); index++) {
		wl_list_for_each(layer, &monitor->layers[index], link) {
			if (layer != taken && layer->layer_surface->initialized
					&& !fnmatch(sideforms[side].app, layer->layer_surface->namespace, 0))
				return layer;
		}
	}
	return NULL;
}

void
arrangelayer(Monitor *monitor, struct wl_list *list, struct wlr_box *usable_area, int exclusive,
		LayerSurface *const apps[2])
{
	LayerSurface *layer;
	struct wlr_box full_area = monitor->geometry;

	wl_list_for_each(layer, list, link) {
		struct wlr_layer_surface_v1 *layer_surface = layer->layer_surface;

		if (!layer_surface->initialized || layer == apps[TrayLeft] || layer == apps[TrayRight])
			continue;

		if (exclusive != (layer_surface->current.exclusive_zone > 0))
			continue;

		wlr_scene_layer_surface_v1_configure(layer->scene_layer, &full_area, usable_area);
		wlr_scene_node_set_position(&layer->popups->node, layer->scene->node.x, layer->scene->node.y);
		setlayerborder(layer);
	}
}

void
arrangelayers(Monitor *monitor)
{
	int index;
	struct wlr_box usable_area = monitor->geometry, layer_area;
	LayerSurface *layer, *apps[2];
	uint32_t layers_above_shell[] = {
		ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
		ZWLR_LAYER_SHELL_V1_LAYER_TOP,
	};
	if (!monitor->wlr_output->enabled)
		return;
	apps[TrayLeft] = sideapp(monitor, TrayLeft, NULL);
	apps[TrayRight] = sideapp(monitor, TrayRight, apps[TrayLeft]);

	/* Arrange exclusive surfaces from top->bottom */
	for (index = 3; index >= 0; index--)
		arrangelayer(monitor, &monitor->layers[index], &usable_area, 1, apps);

	layer_area = usable_area;
	placetrays(monitor, &usable_area, apps);
	/* the tab row takes the top cell of what the bar and the trays leave */
	monitor->tabrow = usable_area;
	monitor->tabrow.height = MIN((int)cellheight, usable_area.height);
	usable_area.y += monitor->tabrow.height;
	usable_area.height -= monitor->tabrow.height;
	drawtabrow(monitor);
	/* the other layers, popups among them, lie over the trays but under the tab row */
	layer_area.y = usable_area.y;
	layer_area.height = usable_area.height;

	if (!wlr_box_equal(&usable_area, &monitor->windowarea)) {
		monitor->windowarea = usable_area;
		arrange(monitor);
	}

	/* Arrange non-exlusive surfaces from top->bottom */
	for (index = 3; index >= 0; index--)
		arrangelayer(monitor, &monitor->layers[index], &layer_area, 0, apps);

	/* Find topmost exclusive keyboard layer, if such a layer exists */
	for (index = 0; index < (int)LENGTH(layers_above_shell); index++) {
		wl_list_for_each_reverse(layer, &monitor->layers[layers_above_shell[index]], link) {
			if (locked || !layer->mapped || layer->layer_surface->current.keyboard_interactive
					!= ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE)
				continue;
			/* Deactivate the focused client. */
			focusclient(NULL);
			exclusive_focus = layer;
			client_notify_enter(layer->layer_surface->surface, wlr_seat_get_keyboard(seat));
			return;
		}
	}
}

void
commitlayersurfacenotify(struct wl_listener *listener, void *data)
{
	LayerSurface *layer = wl_container_of(listener, layer, surface_commit);
	struct wlr_layer_surface_v1 *layer_surface = layer->layer_surface;
	struct wlr_scene_tree *scene_layer = layers[layermap[layer_surface->current.layer]];
	struct wlr_layer_surface_v1_state old_state;
	int newly_mapped;

	if (layer->layer_surface->initial_commit) {
		client_set_scale(layer_surface->surface, layer->monitor->wlr_output->scale);

		/* Temporarily set the layer's current state to pending
		 * so that we can easily arrange it */
		old_state = layer->layer_surface->current;
		layer->layer_surface->current = layer->layer_surface->pending;
		arrangelayers(layer->monitor);
		layer->layer_surface->current = old_state;
		return;
	}
	/* a commit that only resizes the buffer arranges nothing */
	setlayerborder(layer);

	if (layer_surface->current.committed == 0 && layer->mapped == layer_surface->surface->mapped)
		return;
	newly_mapped = !layer->mapped && layer_surface->surface->mapped;
	layer->mapped = layer_surface->surface->mapped;

	if (scene_layer != layer->scene->node.parent) {
		wlr_scene_node_reparent(&layer->scene->node, scene_layer);
		wl_list_remove(&layer->link);
		wl_list_insert(&layer->monitor->layers[layer_surface->current.layer], &layer->link);
		wlr_scene_node_reparent(&layer->popups->node, (layer_surface->current.layer
				< ZWLR_LAYER_SHELL_V1_LAYER_TOP ? layers[LyrTop] : scene_layer));
	}

	arrangelayers(layer->monitor);
	if (newly_mapped && layer_surface->current.layer >= ZWLR_LAYER_SHELL_V1_LAYER_TOP)
		focuslayer(layer);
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
	createborder(layer->border, layer->scene, layer, bordercolor);

	layer->framed = appborder(layer_surface->namespace);

	wl_list_insert(&layer->monitor->layers[layer_surface->pending.layer],&layer->link);
	wlr_surface_send_enter(surface, layer_surface->output);
}

void
destroylayersurfacenotify(struct wl_listener *listener, void *data)
{
	LayerSurface *layer = wl_container_of(listener, layer, destroy);

	wl_list_remove(&layer->link);
	wl_list_remove(&layer->destroy.link);
	wl_list_remove(&layer->unmap.link);
	wl_list_remove(&layer->surface_commit.link);
	wlr_scene_node_destroy(&layer->scene->node);
	wlr_scene_node_destroy(&layer->popups->node);
	free(layer);
}

/* an on-demand layer has the keyboard until a window takes it, by a click or a focus change */
void
focuslayer(LayerSurface *layer)
{
	if (locked || exclusive_focus
			|| layer->layer_surface->current.keyboard_interactive
				!= ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_ON_DEMAND
			|| layer->layer_surface->surface == seat->keyboard_state.focused_surface)
		return;
	focusclient(NULL);
	client_notify_enter(layer->layer_surface->surface, wlr_seat_get_keyboard(seat));
}

/* a framed layer's border follows the keyboard */
void
keyboardfocusnotify(struct wl_listener *listener, void *data)
{
	Monitor *monitor;
	LayerSurface *layer;
	int index;

	wl_list_for_each(monitor, &monitors, link) {
		for (index = 0; index < (int)LENGTH(monitor->layers); index++) {
			wl_list_for_each(layer, &monitor->layers[index], link)
				setlayerborder(layer);
		}
	}
}

/* after a reload: the (border ...) forms may have changed */
void
matchborders(void)
{
	Monitor *monitor;
	LayerSurface *layer;
	int index;

	wl_list_for_each(monitor, &monitors, link) {
		for (index = 0; index < (int)LENGTH(monitor->layers); index++) {
			wl_list_for_each(layer, &monitor->layers[index], link) {
				layer->framed = appborder(layer->layer_surface->namespace);
				setlayerborder(layer);
			}
		}
	}
}

/* a side's app fills the side, whatever size it asked */
void
placesideapp(LayerSurface *layer, struct wlr_box box, int shown)
{
	wlr_scene_node_set_enabled(&layer->scene->node, shown && layer->mapped);
	wlr_scene_node_set_position(&layer->scene->node, box.x, box.y);
	wlr_scene_node_set_position(&layer->popups->node, box.x, box.y);
	wlr_layer_surface_v1_configure(layer->layer_surface, (uint32_t)box.width, (uint32_t)box.height);
	setlayerborder(layer);
}

/* a layer a (border ...) form names is framed outside its surface, which the protocol places and sizes */
void
setlayerborder(LayerSurface *layer)
{
	struct wlr_surface *surface = layer->layer_surface->surface;
	int width = layer->framed ? (int)borderpixels : 0;

	placeborder(layer->border, (struct wlr_box){ -width, -width,
			surface->current.width + 2 * width, surface->current.height + 2 * width }, width);
	colorborder(layer->border, surface == seat->keyboard_state.focused_surface ? focuscolor : bordercolor);
}

/* the windows take the keyboard back from an on-demand layer, which a popup closes on */
void
unfocuslayer(void)
{
	LayerSurface *layer;

	if (toplevel_from_wlr_surface(seat->keyboard_state.focused_surface, NULL, &layer) == LayerShell
			&& layer != exclusive_focus)
		focusclient(focustop(selectedmonitor));
}

void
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
		focusclient(focustop(selectedmonitor));
	motionnotify(0, NULL, 0, 0, 0, 0);
}
