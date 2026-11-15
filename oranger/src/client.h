/*
 * Attempt to consolidate unavoidable suck into one file, away from dwl.c.  This
 * file is not meant to be pretty.  We use a .h file with static inline
 * functions instead of a separate .c module, or function pointers like sway, so
 * that they will simply compile out if the chosen #defines leave them unused.
 */

/* Leave these functions first; they're used in the others */
static inline int
client_is_x11(Client *client)
{
#ifdef XWAYLAND
	return client->type == X11;
#endif
	return 0;
}

static inline struct wlr_surface *
client_surface(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->surface;
#endif
	return client->surface.xdg->surface;
}

static inline int
toplevel_from_wlr_surface(struct wlr_surface *surface, Client **foundclient, LayerSurface **foundlayer)
{
	struct wlr_xdg_surface *xdg_surface, *parent_xdg_surface;
	struct wlr_surface *root_surface;
	struct wlr_layer_surface_v1 *layer_surface;
	Client *client = NULL;
	LayerSurface *layer = NULL;
	int type = -1;
#ifdef XWAYLAND
	struct wlr_xwayland_surface *xwayland_surface;
#endif

	if (!surface)
		return -1;
	root_surface = wlr_surface_get_root_surface(surface);

#ifdef XWAYLAND
	if ((xwayland_surface = wlr_xwayland_surface_try_from_wlr_surface(root_surface))) {
		client = xwayland_surface->data;
		type = client->type;
		goto end;
	}
#endif

	if ((layer_surface = wlr_layer_surface_v1_try_from_wlr_surface(root_surface))) {
		layer = layer_surface->data;
		type = LayerShell;
		goto end;
	}

	xdg_surface = wlr_xdg_surface_try_from_wlr_surface(root_surface);
	while (xdg_surface) {
		parent_xdg_surface = NULL;
		switch (xdg_surface->role) {
		case WLR_XDG_SURFACE_ROLE_POPUP:
			if (!xdg_surface->popup || !xdg_surface->popup->parent)
				return -1;

			parent_xdg_surface = wlr_xdg_surface_try_from_wlr_surface(xdg_surface->popup->parent);

			if (!parent_xdg_surface)
				return toplevel_from_wlr_surface(xdg_surface->popup->parent, foundclient, foundlayer);

			xdg_surface = parent_xdg_surface;
			break;
		case WLR_XDG_SURFACE_ROLE_TOPLEVEL:
			client = xdg_surface->data;
			type = client->type;
			goto end;
		case WLR_XDG_SURFACE_ROLE_NONE:
			return -1;
		}
	}

end:
	if (foundlayer)
		*foundlayer = layer;
	if (foundclient)
		*foundclient = client;
	return type;
}

/* The others */
static inline void
client_activate_surface(struct wlr_surface *surface, int activated)
{
	struct wlr_xdg_toplevel *toplevel;
#ifdef XWAYLAND
	struct wlr_xwayland_surface *xwayland_surface;
	if ((xwayland_surface = wlr_xwayland_surface_try_from_wlr_surface(surface))) {
		wlr_xwayland_surface_activate(xwayland_surface, activated);
		return;
	}
#endif
	if ((toplevel = wlr_xdg_toplevel_try_from_wlr_surface(surface)))
		wlr_xdg_toplevel_set_activated(toplevel, activated);
}

static inline uint32_t
client_set_bounds(Client *client, int32_t width, int32_t height)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return 0;
#endif
	if (wl_resource_get_version(client->surface.xdg->toplevel->resource) >=
			XDG_TOPLEVEL_CONFIGURE_BOUNDS_SINCE_VERSION && width >= 0 && height >= 0
			&& (client->bounds.width != width || client->bounds.height != height)) {
		client->bounds.width = width;
		client->bounds.height = height;
		return wlr_xdg_toplevel_set_bounds(client->surface.xdg->toplevel, width, height);
	}
	return 0;
}

static inline const char *
client_get_appid(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->class ? client->surface.xwayland->class : "broken";
#endif
	return client->surface.xdg->toplevel->app_id ? client->surface.xdg->toplevel->app_id : "broken";
}

static inline void
client_get_clip(Client *client, struct wlr_box *clip)
{
	*clip = (struct wlr_box){
		.x = 0,
		.y = 0,
		.width = client->geometry.width - client->borderwidth,
		.height = client->geometry.height - client->borderwidth,
	};

#ifdef XWAYLAND
	if (client_is_x11(client))
		return;
#endif

	clip->x = client->surface.xdg->geometry.x;
	clip->y = client->surface.xdg->geometry.y;
}

static inline void
client_get_geometry(Client *client, struct wlr_box *geometry)
{
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		geometry->x = client->surface.xwayland->x;
		geometry->y = client->surface.xwayland->y;
		geometry->width = client->surface.xwayland->width;
		geometry->height = client->surface.xwayland->height;
		return;
	}
#endif
	*geometry = client->surface.xdg->geometry;
}

static inline Client *
client_get_parent(Client *client)
{
	Client *parent = NULL;
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		if (client->surface.xwayland->parent)
			toplevel_from_wlr_surface(client->surface.xwayland->parent->surface, &parent, NULL);
		return parent;
	}
#endif
	if (client->surface.xdg->toplevel->parent)
		toplevel_from_wlr_surface(client->surface.xdg->toplevel->parent->base->surface, &parent, NULL);
	return parent;
}

static inline int
client_has_children(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return !wl_list_empty(&client->surface.xwayland->children);
#endif
	/* surface.xdg->link is never empty because it always contains at least the
	 * surface itself. */
	return wl_list_length(&client->surface.xdg->link) > 1;
}

static inline pid_t
client_get_pid(Client *client)
{
	pid_t pid = 0;
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->pid;
#endif
	wl_client_get_credentials(client->surface.xdg->client->client, &pid, NULL, NULL);
	return pid;
}

static inline const char *
client_get_title(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->title ? client->surface.xwayland->title : "broken";
#endif
	return client->surface.xdg->toplevel->title ? client->surface.xdg->toplevel->title : "broken";
}

static inline int
client_is_float_type(Client *client)
{
	struct wlr_xdg_toplevel *toplevel;
	struct wlr_xdg_toplevel_state state;

#ifdef XWAYLAND
	if (client_is_x11(client)) {
		struct wlr_xwayland_surface *surface = client->surface.xwayland;
		xcb_size_hints_t *size_hints = surface->size_hints;
		if (surface->modal)
			return 1;

		if (wlr_xwayland_surface_has_window_type(surface, WLR_XWAYLAND_NET_WM_WINDOW_TYPE_DIALOG)
				|| wlr_xwayland_surface_has_window_type(surface, WLR_XWAYLAND_NET_WM_WINDOW_TYPE_SPLASH)
				|| wlr_xwayland_surface_has_window_type(surface, WLR_XWAYLAND_NET_WM_WINDOW_TYPE_TOOLBAR)
				|| wlr_xwayland_surface_has_window_type(surface, WLR_XWAYLAND_NET_WM_WINDOW_TYPE_UTILITY)) {
			return 1;
		}

		return size_hints && size_hints->min_width > 0 && size_hints->min_height > 0
			&& (size_hints->max_width == size_hints->min_width
				|| size_hints->max_height == size_hints->min_height);
	}
#endif

	toplevel = client->surface.xdg->toplevel;
	state = toplevel->current;
	return toplevel->parent || (state.min_width != 0 && state.min_height != 0
		&& (state.min_width == state.max_width
			|| state.min_height == state.max_height));
}

static inline int
client_is_rendered_on_mon(Client *client, Monitor *monitor)
{
	/* This is needed for when you don't want to check formal assignment,
	 * but rather actual displaying of the pixels.
	 * Usually VISIBLEON suffices and is also faster. */
	struct wlr_surface_output *surface_output;
	int unused_layoutx, unused_layouty;
	if (!wlr_scene_node_coords(&client->scene->node, &unused_layoutx, &unused_layouty))
		return 0;
	wl_list_for_each(surface_output, &client_surface(client)->current_outputs, link)
		if (surface_output->output == monitor->wlr_output)
			return 1;
	return 0;
}

static inline int
client_is_stopped(Client *client)
{
	int process;
	siginfo_t information = {0};
#ifdef XWAYLAND
	if (client_is_x11(client))
		return 0;
#endif

	wl_client_get_credentials(client->surface.xdg->client->client, &process, NULL, NULL);
	if (waitid(P_PID, process, &information, WNOHANG|WCONTINUED|WSTOPPED|WNOWAIT) < 0) {
		/* This process is not our child process, while is very unlikely that
		 * it is stopped, in order to do not skip frames, assume that it is. */
		if (errno == ECHILD)
			return 1;
	} else if (information.si_pid) {
		if (information.si_code == CLD_STOPPED || information.si_code == CLD_TRAPPED)
			return 1;
		if (information.si_code == CLD_CONTINUED)
			return 0;
	}

	return 0;
}

static inline int
client_is_unmanaged(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->override_redirect;
#endif
	return 0;
}

static inline void
client_notify_enter(struct wlr_surface *surface, struct wlr_keyboard *keyboard)
{
	if (keyboard)
		wlr_seat_keyboard_notify_enter(seat, surface, keyboard->keycodes,
				keyboard->num_keycodes, &keyboard->modifiers);
	else
		wlr_seat_keyboard_notify_enter(seat, surface, NULL, 0, NULL);
}

static inline void
client_send_close(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		wlr_xwayland_surface_close(client->surface.xwayland);
		return;
	}
#endif
	wlr_xdg_toplevel_send_close(client->surface.xdg->toplevel);
}

static inline void
client_set_border_color(Client *client, const float color[static 4])
{
	int index;
	for (index = 0; index < 4; index++)
		wlr_scene_rect_set_color(client->border[index], color);
}

static inline void
client_set_fullscreen(Client *client, int fullscreen)
{
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		wlr_xwayland_surface_set_fullscreen(client->surface.xwayland, fullscreen);
		return;
	}
#endif
	wlr_xdg_toplevel_set_fullscreen(client->surface.xdg->toplevel, fullscreen);
}

static inline void
client_set_scale(struct wlr_surface *surface, float scale)
{
	wlr_fractional_scale_v1_notify_scale(surface, scale);
	wlr_surface_set_preferred_buffer_scale(surface, (int32_t)ceilf(scale));
}

static inline uint32_t
client_set_size(Client *client, uint32_t width, uint32_t height)
{
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		wlr_xwayland_surface_configure(client->surface.xwayland,
				client->geometry.x + client->borderwidth, client->geometry.y + client->borderwidth, width, height);
		return 0;
	}
#endif
	if ((int32_t)width == client->surface.xdg->toplevel->current.width
			&& (int32_t)height == client->surface.xdg->toplevel->current.height)
		return 0;
	return wlr_xdg_toplevel_set_size(client->surface.xdg->toplevel, (int32_t)width, (int32_t)height);
}

static inline void
client_set_tiled(Client *client, uint32_t edges)
{
#ifdef XWAYLAND
	if (client_is_x11(client)) {
		wlr_xwayland_surface_set_maximized(client->surface.xwayland,
				edges != WLR_EDGE_NONE, edges != WLR_EDGE_NONE);
		return;
  }
#endif
	if (wl_resource_get_version(client->surface.xdg->toplevel->resource)
			>= XDG_TOPLEVEL_STATE_TILED_RIGHT_SINCE_VERSION) {
		wlr_xdg_toplevel_set_tiled(client->surface.xdg->toplevel, edges);
	} else {
		wlr_xdg_toplevel_set_maximized(client->surface.xdg->toplevel, edges != WLR_EDGE_NONE);
	}
}

static inline void
client_set_suspended(Client *client, int suspended)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return;
#endif

	wlr_xdg_toplevel_set_suspended(client->surface.xdg->toplevel, suspended);
}

static inline int
client_wants_focus(Client *client)
{
#ifdef XWAYLAND
	return client_is_unmanaged(client)
		&& wlr_xwayland_surface_override_redirect_wants_focus(client->surface.xwayland)
		&& wlr_xwayland_surface_icccm_input_model(client->surface.xwayland) != WLR_ICCCM_INPUT_MODEL_NONE;
#endif
	return 0;
}

static inline int
client_wants_fullscreen(Client *client)
{
#ifdef XWAYLAND
	if (client_is_x11(client))
		return client->surface.xwayland->fullscreen;
#endif
	return client->surface.xdg->toplevel->requested.fullscreen;
}
