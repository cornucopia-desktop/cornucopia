/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "client.h"

/* opaque is never faded. If translucent is non-empty, only it is. */
Patterns opaque, translucent;

/* draws client->animation; the client is still sized to client->geometry, so it renders once
 * per change, not once per frame */
void
drawgeom(Client *client)
{
	struct wlr_box box = client->animation, clip;

	wlr_scene_node_set_position(&client->scene->node, box.x, box.y);
	wlr_scene_node_set_position(&client->scene_surface->node, client->borderwidth, client->borderwidth);
	wlr_scene_rect_set_size(client->border[0], box.width, client->borderwidth);
	wlr_scene_rect_set_size(client->border[1], box.width, client->borderwidth);
	wlr_scene_rect_set_size(client->border[2], client->borderwidth, box.height - 2 * client->borderwidth);
	wlr_scene_rect_set_size(client->border[3], client->borderwidth, box.height - 2 * client->borderwidth);
	wlr_scene_node_set_position(&client->border[1]->node, 0, box.height - client->borderwidth);
	wlr_scene_node_set_position(&client->border[2]->node, 0, client->borderwidth);
	wlr_scene_node_set_position(&client->border[3]->node, box.width - client->borderwidth, client->borderwidth);

	/* this is a no-op if size hasn't changed */
	client->resize = client_set_size(client, client->geometry.width - 2 * client->borderwidth,
			client->geometry.height - 2 * client->borderwidth);
	client_get_clip(client, &clip);
	clip.width = box.width - client->borderwidth;
	clip.height = box.height - client->borderwidth;
	wlr_scene_subsurface_tree_set_clip(&client->scene_surface->node, &clip);
}

/* x += (target - x) / divisor, stepped from rendermon */
int
animate(Client *client)
{
	return animation_enabled && !client->isfullscreen;
}

static int
step(int now, int target)
{
	int distance = target - now;

	if (distance > -animation_snap && distance < animation_snap)
		return target;
	/* Round away from zero, or the last pixel never arrives. */
	return now + (distance > 0 ? (distance + animation_divisor - 1) : (distance - animation_divisor + 1)) / animation_divisor;
}

int
animstep(Monitor *monitor)
{
	Client *client;
	int moving = 0;

	if (!animation_enabled)
		return 0;
	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor || !client_surface(client)->mapped)
			continue;
		if (client->animation.x == client->geometry.x && client->animation.y == client->geometry.y
				&& client->animation.width == client->geometry.width
				&& client->animation.height == client->geometry.height)
			continue;
		client->animation.x = step(client->animation.x, client->geometry.x);
		client->animation.y = step(client->animation.y, client->geometry.y);
		client->animation.width = step(client->animation.width, client->geometry.width);
		client->animation.height = step(client->animation.height, client->geometry.height);
		drawgeom(client);
		moving = 1;
	}
	return moving;
}

void
patclear(Patterns *patterns)
{
	while (patterns->count)
		regfree(&patterns->expressions[--patterns->count]);
	free(patterns->expressions);
	patterns->expressions = NULL;
}

static int
patmatch(const Patterns *patterns, Client *client)
{
	const char *appid = client_get_appid(client), *title = client_get_title(client);
	size_t index;

	for (index = 0; index < patterns->count; index++) {
		if ((appid && regexec(&patterns->expressions[index], appid, 0, NULL, 0) == 0)
				|| (title && regexec(&patterns->expressions[index], title, 0, NULL, 0) == 0))
			return 1;
	}
	return 0;
}

/* 1.0 means leave it alone, which is also what happens with no config. */
static float
clientopacity(Client *client, int focused)
{
	/* the lists decide who fades at all, focus only how much */
	if (patmatch(&opaque, client))
		return 1.0f;
	if (translucent.count && !patmatch(&translucent, client))
		return 1.0f;
	return focused ? active_opacity : inactive_opacity;
}

static void
setbufferopacity(struct wlr_scene_buffer *buffer, int surfacex, int surfacey, void *data)
{
	float opacity = *(float *)data;
	pixman_region32_t none;

	wlr_scene_buffer_set_opacity(buffer, opacity);

	/* an opaque region is blitted, not blended, so opacity would be ignored.
	 * The scene rebuilds it every commit, so this lasts one frame. */
	if (opacity < 1.0f) {
		pixman_region32_init(&none);
		wlr_scene_buffer_set_opaque_region(buffer, &none);
		pixman_region32_fini(&none);
	}
}

void
applyopacity(Client *client, int focused)
{
	float opacity = clientopacity(client, focused);
	if (client->scene_surface)
		wlr_scene_node_for_each_buffer(&client->scene_surface->node,
				setbufferopacity, &opacity);
}
