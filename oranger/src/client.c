/* See LICENSE file for copyright and license details. */
#include "oranger.h"

static void applybounds(Client *client, struct wlr_box *boundingbox);
static void applyrules(Client *client);
static void commitnotify(struct wl_listener *listener, void *data);
static void commitpopup(struct wl_listener *listener, void *data);
static void destroydecoration(struct wl_listener *listener, void *data);
static void destroynewpopup(struct wl_listener *listener, void *data);
static void destroynotify(struct wl_listener *listener, void *data);
static void adopt(Client *client, Client *parent);
static void focusintab(Client *client);
static void fullscreennotify(struct wl_listener *listener, void *data);
static void mapnotify(struct wl_listener *listener, void *data);
static void maximizenotify(struct wl_listener *listener, void *data);
static void requestdecorationmode(struct wl_listener *listener, void *data);
static void setparent(struct wl_listener *listener, void *data);
static void unmapnotify(struct wl_listener *listener, void *data);
static void updateappid(struct wl_listener *listener, void *data);
static void updatetitle(struct wl_listener *listener, void *data);
#ifdef XWAYLAND
static void activatex11(struct wl_listener *listener, void *data);
static void associatex11(struct wl_listener *listener, void *data);
static void configurex11(struct wl_listener *listener, void *data);
static void dissociatex11(struct wl_listener *listener, void *data);
static void sethints(struct wl_listener *listener, void *data);
#endif

/* a popup before its first commit */
typedef struct {
	struct wlr_xdg_popup *popup;
	struct wl_listener commit;
	struct wl_listener destroy;
} NewPopup;

static unsigned int lastnumber;

/* a child sits centered over its parent's tab, at its own size */
void
adopt(Client *client, Client *parent)
{
	struct wlr_box *area;
	if ((area = parent->monitor ? &parent->monitor->windowarea : NULL)) {
		client->geometry.x = area->x + (area->width - MIN(client->geometry.width, area->width)) / 2;
		client->geometry.y = area->y + (area->height - MIN(client->geometry.height, area->height)) / 2;
	}
	client->tag = parent->tag; /* setmon sets it only on a new monitor */
	setmon(client, parent->monitor, parent->tag);
	resize(client, client->geometry);
}

/* inside the area, and at least one pixel past the borders */
void
applybounds(Client *client, struct wlr_box *boundingbox)
{
	client->geometry.width = MAX(1 + 2 * (int)client->borderwidth, MIN(client->geometry.width, boundingbox->width));
	client->geometry.height = MAX(1 + 2 * (int)client->borderwidth, MIN(client->geometry.height, boundingbox->height));
	client->geometry.x = MAX(boundingbox->x, MIN(client->geometry.x, boundingbox->x + boundingbox->width - client->geometry.width));
	client->geometry.y = MAX(boundingbox->y, MIN(client->geometry.y, boundingbox->y + boundingbox->height - client->geometry.height));
}

void
applyrules(Client *client)
{
	/* rule matching */
	const char *appid, *title;
	uint32_t ruletag = 0;
	const Rule *rule;
	Monitor *target = selectedmonitor, *home;

	appid = client_get_appid(client);
	title = client_get_title(client);

	for (rule = rules; rule < rules + rulecount; rule++) {
		if ((!rule->title || strstr(title, rule->title))
				&& (!rule->id || strstr(appid, rule->id)))
			ruletag = rule->tags;
	}

	if (ruletag && (home = taghome(ruletag)))
		target = home;
	if (!ruletag && target)
		ruletag = target->tag;
	setmon(client, target, ruletag);
}

void
commitnotify(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, commit);

	if (client->surface.xdg->initial_commit) {
		/*
		 * Get the monitor this client will be rendered on
		 * Note that if the user set a rule in which the client is placed on
		 * a different monitor based on its title, this will likely select
		 * a wrong monitor.
		 */
		applyrules(client);
		if (client->monitor) {
			client_set_scale(client_surface(client), client->monitor->wlr_output->scale);
		}
		setmon(client, NULL, 0); /* Make sure to reapply rules in mapnotify() */

		wlr_xdg_toplevel_set_wm_capabilities(client->surface.xdg->toplevel,
				WLR_XDG_TOPLEVEL_WM_CAPABILITIES_FULLSCREEN);
		if (client->decoration)
			requestdecorationmode(&client->set_decoration_mode, client->decoration);
		wlr_xdg_toplevel_set_size(client->surface.xdg->toplevel, 0, 0);
		return;
	}

	resize(client, client->geometry);

	/* mark a pending resize as completed */
	if (client->resize && client->resize <= client->surface.xdg->current.configure_serial)
		client->resize = 0;
}

void
commitpopup(struct wl_listener *listener, void *data)
{
	NewPopup *newpopup = wl_container_of(listener, newpopup, commit);
	struct wlr_xdg_popup *popup = newpopup->popup;
	LayerSurface *layer = NULL;
	Client *client = NULL;
	struct wlr_box box;
	int type = -1;

	if (!popup->base->initial_commit)
		return;
	destroynewpopup(&newpopup->destroy, NULL);

	type = toplevel_from_wlr_surface(popup->base->surface, &client, &layer);
	if (!popup->parent || type < 0)
		return;
	popup->base->surface->data = wlr_scene_xdg_surface_create(
			popup->parent->data, popup->base);
	if ((layer && !layer->monitor) || (client && !client->monitor)) {
		wlr_xdg_popup_destroy(popup);
		return;
	}
	if (client)
		setopacity(client);
	box = type == LayerShell ? layer->monitor->geometry : client->monitor->windowarea;
	box.x -= (type == LayerShell ? layer->scene->node.x : client->geometry.x);
	box.y -= (type == LayerShell ? layer->scene->node.y : client->geometry.y);
	wlr_xdg_popup_unconstrain_from_box(popup, &box);
}

/* four rects, top, bottom, left, right; each knows its owner, as xytonode asks */
void
createborder(struct wlr_scene_rect *border[static 4], struct wlr_scene_tree *parent, void *owner,
		const float color[static 4])
{
	int index;
	for (index = 0; index < 4; index++) {
		border[index] = wlr_scene_rect_create(parent, 0, 0, color);
		border[index]->node.data = owner;
	}
}

/* the border lines the inside of the box */
void
placeborder(struct wlr_scene_rect *border[static 4], struct wlr_box box, int width)
{
	wlr_scene_rect_set_size(border[0], box.width, width);
	wlr_scene_rect_set_size(border[1], box.width, width);
	wlr_scene_rect_set_size(border[2], width, box.height - 2 * width);
	wlr_scene_rect_set_size(border[3], width, box.height - 2 * width);
	wlr_scene_node_set_position(&border[0]->node, box.x, box.y);
	wlr_scene_node_set_position(&border[1]->node, box.x, box.y + box.height - width);
	wlr_scene_node_set_position(&border[2]->node, box.x, box.y + width);
	wlr_scene_node_set_position(&border[3]->node, box.x + box.width - width, box.y + width);
}

void
colorborder(struct wlr_scene_rect *border[static 4], const float color[static 4])
{
	int index;
	for (index = 0; index < 4; index++)
		wlr_scene_rect_set_color(border[index], color);
}

void
createdecoration(struct wl_listener *listener, void *data)
{
	struct wlr_xdg_toplevel_decoration_v1 *decoration = data;
	Client *client = decoration->toplevel->base->data;
	client->decoration = decoration;

	LISTEN(&decoration->events.request_mode, &client->set_decoration_mode, requestdecorationmode);
	LISTEN(&decoration->events.destroy, &client->destroy_decoration, destroydecoration);

	requestdecorationmode(&client->set_decoration_mode, decoration);
}

void
createnotify(struct wl_listener *listener, void *data)
{
	/* This event is raised when a client creates a new toplevel (application window). */
	struct wlr_xdg_toplevel *toplevel = data;
	Client *client = NULL;

	/* Allocate a Client for this surface */
	client = toplevel->base->data = ecalloc(1, sizeof(*client));
	client->surface.xdg = toplevel->base;
	client->borderwidth = borderpixels;

	LISTEN(&toplevel->base->surface->events.commit, &client->commit, commitnotify);
	LISTEN(&toplevel->base->surface->events.map, &client->map, mapnotify);
	LISTEN(&toplevel->base->surface->events.unmap, &client->unmap, unmapnotify);
	LISTEN(&toplevel->events.destroy, &client->destroy, destroynotify);
	LISTEN(&toplevel->events.request_fullscreen, &client->fullscreen, fullscreennotify);
	LISTEN(&toplevel->events.request_maximize, &client->maximize, maximizenotify);
	LISTEN(&toplevel->events.set_title, &client->set_title, updatetitle);
	LISTEN(&toplevel->events.set_app_id, &client->set_appid, updateappid);
	LISTEN(&toplevel->events.set_parent, &client->set_parent, setparent);
}

void
createpopup(struct wl_listener *listener, void *data)
{
	/* This event is raised when a client (either xdg-shell or layer-shell)
	 * creates a new popup. */
	NewPopup *newpopup = ecalloc(1, sizeof(*newpopup));
	newpopup->popup = data;
	LISTEN(&newpopup->popup->base->surface->events.commit, &newpopup->commit, commitpopup);
	LISTEN(&newpopup->popup->events.destroy, &newpopup->destroy, destroynewpopup);
}

void
destroydecoration(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, destroy_decoration);

	wl_list_remove(&client->destroy_decoration.link);
	wl_list_remove(&client->set_decoration_mode.link);
}

void
destroynewpopup(struct wl_listener *listener, void *data)
{
	NewPopup *newpopup = wl_container_of(listener, newpopup, destroy);

	wl_list_remove(&newpopup->commit.link);
	wl_list_remove(&newpopup->destroy.link);
	free(newpopup);
}

void
destroynotify(struct wl_listener *listener, void *data)
{
	/* Called when the xdg_toplevel is destroyed. */
	Client *client = wl_container_of(listener, client, destroy);
	wl_list_remove(&client->destroy.link);
	wl_list_remove(&client->set_title.link);
	wl_list_remove(&client->set_appid.link);
	wl_list_remove(&client->set_parent.link);
	wl_list_remove(&client->fullscreen.link);
#ifdef XWAYLAND
	if (client->type != XDGShell) {
		wl_list_remove(&client->activate.link);
		wl_list_remove(&client->associate.link);
		wl_list_remove(&client->configure.link);
		wl_list_remove(&client->dissociate.link);
		wl_list_remove(&client->set_hints.link);
	} else
#endif
	{
		wl_list_remove(&client->commit.link);
		wl_list_remove(&client->map.link);
		wl_list_remove(&client->unmap.link);
		wl_list_remove(&client->maximize.link);
	}
	free(client);
}

void
focusclient(Client *client)
{
	struct wlr_surface *old = seat->keyboard_state.focused_surface;
	int old_client_type;
	Client *old_client = NULL, *shown;
	LayerSurface *old_layer = NULL;

	if (locked)
		return;

	if (client)
		wlr_scene_node_raise_to_top(&client->scene->node);

	if (client && client_surface(client) == old)
		return;

	if ((old_client_type = toplevel_from_wlr_surface(old, &old_client, &old_layer)) == XDGShell) {
		struct wlr_xdg_popup *popup, *nextpopup;
		wl_list_for_each_safe(popup, nextpopup, &old_client->surface.xdg->popups, link)
			wlr_xdg_popup_destroy(popup);
	}

	/* Put the new client atop the focus stack and select its monitor */
	if (client && !client_is_unmanaged(client)) {
		shown = focustop(client->monitor);
		wl_list_remove(&client->focuslink);
		wl_list_insert(&focusorder, &client->focuslink);
		selectedmonitor = client->monitor;
		client->isurgent = 0;
		if (client->monitor && (!shown || rootof(shown) != rootof(client)))
			arrange(client->monitor);

		/* Don't change border color if there is an exclusive focus or we are
		 * handling a drag operation */
		if (!exclusive_focus && !seat->drag)
			colorborder(client->border, focuscolor);
	}

	/* Deactivate old client if focus is changing */
	if (old && (!client || client_surface(client) != old)) {
		/* If an exclusive layer is focused, don't focus or activate the client,
		 * but only update its position in fstack to render its border with focuscolor
		 * and focus it after the layer is closed. */
		if (old_client_type == LayerShell && old_layer == exclusive_focus) {
			return;
		} else if (old_client && old_client == exclusive_focus && client_wants_focus(old_client)) {
			return;
		/* Don't deactivate old client if the new one wants focus, as this causes issues with winecfg
		 * and probably other clients */
		} else if (old_client && !client_is_unmanaged(old_client) && (!client || !client_wants_focus(client))) {
			colorborder(old_client->border, bordercolor);

			client_activate_surface(old, 0);
		}
	}
	printstatus();

	if (!client) {
		/* With no client, all we have left is to clear focus */
		wlr_seat_keyboard_notify_clear_focus(seat);
		return;
	}

	/* Change cursor surface */
	motionnotify(0, NULL, 0, 0, 0, 0);

	/* Have a client, so focus its top-level wlr_surface */
	client_notify_enter(client_surface(client), wlr_seat_get_keyboard(seat));

	/* Activate the new client */
	client_activate_surface(client_surface(client), 1);
}

/* the window focused last in the closing window's tab goes first, so the focus stays in that tab */
void
focusintab(Client *client)
{
	Client *other, *root = rootof(client);
	wl_list_for_each(other, &focusorder, focuslink) {
		if (other != client && rootof(other) == root) {
			wl_list_remove(&other->focuslink);
			wl_list_insert(&focusorder, &other->focuslink);
			return;
		}
	}
}

/* We probably should change the name of this: it sounds like it
 * will focus the topmost client of this mon, when actually will
 * only return that client */
Client *
focustop(Monitor *monitor)
{
	Client *client;
	wl_list_for_each(client, &focusorder, focuslink) {
		if (VISIBLEON(client, monitor))
			return client;
	}
	return NULL;
}

void
fullscreennotify(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, fullscreen);
	setfullscreen(client, client_wants_fullscreen(client));
}

void
killclient(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (selected)
		client_send_close(selected);
}

void
mapnotify(struct wl_listener *listener, void *data)
{
	/* Called when the surface is mapped, or ready to display on-screen. */
	Client *parent, *client = wl_container_of(listener, client, map);

	/* Create scene tree for this client and its border */
	client->scene = client_surface(client)->data = wlr_scene_tree_create(layers[LyrTile]);
	/* Enabled later by a call to arrange() */
	wlr_scene_node_set_enabled(&client->scene->node, client_is_unmanaged(client));
	client->scene_surface = client->type == XDGShell
			? wlr_scene_xdg_surface_create(client->scene, client->surface.xdg)
			: wlr_scene_subsurface_tree_create(client->scene, client_surface(client));
	client->scene->node.data = client->scene_surface->node.data = client;
	client->opacity = appopacity(client_get_appid(client));

	client_get_geometry(client, &client->geometry);

	/* Handle unmanaged clients first so we can return prior create borders */
	if (client_is_unmanaged(client)) {
		wlr_scene_node_reparent(&client->scene->node, layers[LyrFloat]);
		wlr_scene_node_set_position(&client->scene->node, client->geometry.x, client->geometry.y);
		client_set_size(client, client->geometry.width, client->geometry.height);
		if (client_wants_focus(client)) {
			focusclient(client);
			exclusive_focus = client;
		}
		return;
	}

	setopacity(client);
	createborder(client->border, client->scene, client, client->isurgent ? urgentcolor : bordercolor);

	/* Initialize client geometry with room for border */
	client_set_tiled(client, WLR_EDGE_TOP | WLR_EDGE_BOTTOM | WLR_EDGE_LEFT | WLR_EDGE_RIGHT);
	client->geometry.width += 2 * client->borderwidth;
	client->geometry.height += 2 * client->borderwidth;

	/* new tabs go last */
	wl_list_insert(clients.prev, &client->link);
	client->number = ++lastnumber;
	wl_list_insert(&focusorder, &client->focuslink);

	if ((parent = client_get_parent(client)))
		adopt(client, parent);
	else
		applyrules(client);
	printstatus();
}

void
maximizenotify(struct wl_listener *listener, void *data)
{
	/* This event is raised when a client would like to maximize itself,
	 * typically because the user clicked on the maximize button on
	 * client-side decorations. dwl doesn't support maximization, but
	 * to conform to xdg-shell protocol we still must send a configure.
	 * Since xdg-shell protocol v5 we should ignore request of unsupported
	 * capabilities, just schedule a empty configure when the client uses <5
	 * protocol version
	 * wlr_xdg_surface_schedule_configure() is used to send an empty reply. */
	Client *client = wl_container_of(listener, client, maximize);
	if (client->surface.xdg->initialized
			&& wl_resource_get_version(client->surface.xdg->toplevel->resource)
					< XDG_TOPLEVEL_WM_CAPABILITIES_SINCE_VERSION)
		wlr_xdg_surface_schedule_configure(client->surface.xdg);
}

void
requestdecorationmode(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, set_decoration_mode);
	if (client->surface.xdg->initialized)
		wlr_xdg_toplevel_decoration_v1_set_mode(client->decoration,
				WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
}

void
resize(Client *client, struct wlr_box geometry)
{
	struct wlr_box clip;

	if (!client->monitor || !client_surface(client)->mapped)
		return;

	client_set_bounds(client, geometry.width, geometry.height);
	client->geometry = geometry;
	if (!client->isfullscreen)
		applybounds(client, &client->monitor->windowarea);

	/* Update scene-graph, including borders */
	wlr_scene_node_set_position(&client->scene->node, client->geometry.x, client->geometry.y);
	wlr_scene_node_set_position(&client->scene_surface->node, client->borderwidth, client->borderwidth);
	placeborder(client->border, (struct wlr_box){ 0, 0, client->geometry.width, client->geometry.height },
			(int)client->borderwidth);

	/* this is a no-op if size hasn't changed */
	client->resize = client_set_size(client, client->geometry.width - 2 * client->borderwidth,
			client->geometry.height - 2 * client->borderwidth);
	client_get_clip(client, &clip);
	wlr_scene_subsurface_tree_set_clip(&client->scene_surface->node, &clip);
}

/* the tab a window belongs to: itself, or its topmost parent */
Client *
rootof(Client *client)
{
	Client *parent;
	while ((parent = client_get_parent(client)))
		client = parent;
	return client;
}

/* wlr_scene_node_for_each_buffer passes over the disabled nodes, and a hidden tab is one */
static void
setnodeopacity(struct wlr_scene_node *node, float opacity)
{
	struct wlr_scene_surface *surface;
	struct wlr_scene_node *child;

	if (node->type == WLR_SCENE_NODE_TREE) {
		wl_list_for_each(child, &wlr_scene_tree_from_node(node)->children, link)
			setnodeopacity(child, opacity);
	} else if (node->type == WLR_SCENE_NODE_BUFFER
			&& (surface = wlr_scene_surface_try_from_buffer(wlr_scene_buffer_from_node(node)))) {
		wlr_scene_surface_set_opacity(surface, opacity);
	}
}

/* On every surface of the window: its own, its subsurfaces and its popups. wlroots keeps it across
 * commits and gives it to new subsurfaces; a new popup needs it set. */
void
setopacity(Client *client)
{
	setnodeopacity(&client->scene->node, client->opacity);
}

void
setfullscreen(Client *client, int fullscreen)
{
	client->isfullscreen = fullscreen;
	if (!client->monitor || !client_surface(client)->mapped)
		return;
	client->borderwidth = fullscreen ? 0 : borderpixels;
	client_set_fullscreen(client, fullscreen);

	if (fullscreen) {
		client->previous = client->geometry;
		resize(client, client->monitor->geometry);
	} else {
		/* a child goes back where it was; arrange refills a tab */
		resize(client, client->previous);
	}
	arrange(client->monitor);
	printstatus();
}

/* a parent can come or go after map: xdg-foreign, WM_TRANSIENT_FOR, a parent closing */
void
setparent(struct wl_listener *listener, void *data)
{
	Client *parent, *client = wl_container_of(listener, client, set_parent);
	if (!client_surface(client) || !client_surface(client)->mapped || client_is_unmanaged(client))
		return;
	if ((parent = client_get_parent(client)))
		adopt(client, parent);
	focusclient(focustop(selectedmonitor));
	if (client->monitor)
		arrange(client->monitor);
	printstatus();
}

void
setmon(Client *client, Monitor *monitor, uint32_t tag)
{
	Monitor *oldmonitor = client->monitor;

	if (oldmonitor == monitor)
		return;
	client->monitor = monitor;
	client->previous = client->geometry;

	/* Scene graph sends surface leave/enter events on move and resize */
	if (oldmonitor)
		arrange(oldmonitor);
	if (monitor) {
		/* Make sure window actually overlaps with the monitor */
		resize(client, client->geometry);
		client->tag = tag;
		setfullscreen(client, client->isfullscreen); /* This will call arrange(c->mon) */
	}
	focusclient(focustop(selectedmonitor));
}

void
unmapnotify(struct wl_listener *listener, void *data)
{
	/* Called when the surface is unmapped, and should no longer be shown. */
	Client *client = wl_container_of(listener, client, unmap);
	if (client == grabclient) {
		cursor_mode = CurNormal;
		grabclient = NULL;
	}

	if (client_is_unmanaged(client)) {
		if (client == exclusive_focus) {
			exclusive_focus = NULL;
			focusclient(focustop(selectedmonitor));
		}
	} else {
		if (client == focustop(client->monitor))
			focusintab(client);
		wl_list_remove(&client->link);
		setmon(client, NULL, 0);
		wl_list_remove(&client->focuslink);
	}

	wlr_scene_node_destroy(&client->scene->node);
	printstatus();
	motionnotify(0, NULL, 0, 0, 0, 0);
}

/* sc2 swaps the app in a window, and the app id with it. */
void
updateappid(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, set_appid);
	if (!client_surface(client) || !client_surface(client)->mapped)
		return;
	client->opacity = appopacity(client_get_appid(client));
	setopacity(client);
	printstatus();
}

void
updatetitle(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, set_title);
	if (client == focustop(client->monitor))
		printstatus();
}

void
urgent(struct wl_listener *listener, void *data)
{
	struct wlr_xdg_activation_v1_request_activate_event *event = data;
	Client *client = NULL;
	toplevel_from_wlr_surface(event->surface, &client, NULL);
	if (!client || client == focustop(selectedmonitor))
		return;

	client->isurgent = 1;
	printstatus();

	if (client_surface(client)->mapped)
		colorborder(client->border, urgentcolor);
}

#ifdef XWAYLAND
void
activatex11(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, activate);

	/* Only "managed" windows can be activated */
	if (!client_is_unmanaged(client))
		wlr_xwayland_surface_activate(client->surface.xwayland, 1);
}

void
associatex11(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, associate);

	LISTEN(&client_surface(client)->events.map, &client->map, mapnotify);
	LISTEN(&client_surface(client)->events.unmap, &client->unmap, unmapnotify);
}

void
configurex11(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, configure);
	struct wlr_xwayland_surface_configure_event *event = data;
	if (!client_surface(client) || !client_surface(client)->mapped) {
		wlr_xwayland_surface_configure(client->surface.xwayland,
				event->x, event->y, event->width, event->height);
		return;
	}
	if (client_is_unmanaged(client)) {
		wlr_scene_node_set_position(&client->scene->node, event->x, event->y);
		wlr_xwayland_surface_configure(client->surface.xwayland,
				event->x, event->y, event->width, event->height);
		return;
	}
	if (client_get_parent(client) && client != grabclient) {
		resize(client, (struct wlr_box){.x = event->x - client->borderwidth,
				.y = event->y - client->borderwidth, .width = event->width + client->borderwidth * 2,
				.height = event->height + client->borderwidth * 2});
	} else {
		arrange(client->monitor);
	}
}

void
createnotifyx11(struct wl_listener *listener, void *data)
{
	struct wlr_xwayland_surface *xwayland_surface = data;
	Client *client;

	/* Allocate a Client for this surface */
	client = xwayland_surface->data = ecalloc(1, sizeof(*client));
	client->surface.xwayland = xwayland_surface;
	client->type = X11;
	client->borderwidth = client_is_unmanaged(client) ? 0 : borderpixels;

	/* Listen to the various events it can emit */
	LISTEN(&xwayland_surface->events.associate, &client->associate, associatex11);
	LISTEN(&xwayland_surface->events.destroy, &client->destroy, destroynotify);
	LISTEN(&xwayland_surface->events.dissociate, &client->dissociate, dissociatex11);
	LISTEN(&xwayland_surface->events.request_activate, &client->activate, activatex11);
	LISTEN(&xwayland_surface->events.request_configure, &client->configure, configurex11);
	LISTEN(&xwayland_surface->events.request_fullscreen, &client->fullscreen, fullscreennotify);
	LISTEN(&xwayland_surface->events.set_hints, &client->set_hints, sethints);
	LISTEN(&xwayland_surface->events.set_title, &client->set_title, updatetitle);
	LISTEN(&xwayland_surface->events.set_class, &client->set_appid, updateappid);
	LISTEN(&xwayland_surface->events.set_parent, &client->set_parent, setparent);
}

void
dissociatex11(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, dissociate);
	wl_list_remove(&client->map.link);
	wl_list_remove(&client->unmap.link);
}

void
sethints(struct wl_listener *listener, void *data)
{
	Client *client = wl_container_of(listener, client, set_hints);
	struct wlr_surface *surface = client_surface(client);
	if (client == focustop(selectedmonitor) || !client->surface.xwayland->hints)
		return;

	client->isurgent = xcb_icccm_wm_hints_get_urgency(client->surface.xwayland->hints);
	printstatus();

	if (client->isurgent && surface && surface->mapped)
		colorborder(client->border, urgentcolor);
}

void
xwaylandready(struct wl_listener *listener, void *data)
{
	struct wlr_xcursor *xcursor;

	/* assign the one and only seat */
	wlr_xwayland_set_seat(xwayland, seat);

	/* Set the default XWayland cursor to match the rest of dwl. */
	if ((xcursor = wlr_xcursor_manager_get_xcursor(cursor_manager, "default", 1)))
		wlr_xwayland_set_cursor(xwayland, wlr_xcursor_image_get_buffer(xcursor->images[0]),
				xcursor->images[0]->hotspot_x, xcursor->images[0]->hotspot_y);
}
#endif
