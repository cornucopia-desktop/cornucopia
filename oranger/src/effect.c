/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "client.h"

/* opaque is never faded. If translucent is non-empty, only it is. */
Patterns opaque, translucent;

/* draws c->anim; the client is still sized to c->geom, so it renders once
 * per change, not once per frame */
void
drawgeom(Client *c)
{
	struct wlr_box g = c->anim, clip;

	wlr_scene_node_set_position(&c->scene->node, g.x, g.y);
	wlr_scene_node_set_position(&c->scene_surface->node, c->bw, c->bw);
	wlr_scene_rect_set_size(c->border[0], g.width, c->bw);
	wlr_scene_rect_set_size(c->border[1], g.width, c->bw);
	wlr_scene_rect_set_size(c->border[2], c->bw, g.height - 2 * c->bw);
	wlr_scene_rect_set_size(c->border[3], c->bw, g.height - 2 * c->bw);
	wlr_scene_node_set_position(&c->border[1]->node, 0, g.height - c->bw);
	wlr_scene_node_set_position(&c->border[2]->node, 0, c->bw);
	wlr_scene_node_set_position(&c->border[3]->node, g.width - c->bw, c->bw);

	/* this is a no-op if size hasn't changed */
	c->resize = client_set_size(c, c->geom.width - 2 * c->bw,
			c->geom.height - 2 * c->bw);
	client_get_clip(c, &clip);
	clip.width = g.width - c->bw;
	clip.height = g.height - c->bw;
	wlr_scene_subsurface_tree_set_clip(&c->scene_surface->node, &clip);
}

/* x += (target - x) / divisor, stepped from rendermon */
int
animate(Client *c)
{
	return anim_enabled && !c->isfullscreen;
}

static int
step(int now, int target)
{
	int d = target - now;

	if (d > -anim_snap && d < anim_snap)
		return target;
	/* Round away from zero, or the last pixel never arrives. */
	return now + (d > 0 ? (d + anim_divisor - 1) : (d - anim_divisor + 1)) / anim_divisor;
}

int
animstep(Monitor *m)
{
	Client *c;
	int moving = 0;

	if (!anim_enabled)
		return 0;
	wl_list_for_each(c, &clients, link) {
		if (c->mon != m || !client_surface(c)->mapped)
			continue;
		if (c->anim.x == c->geom.x && c->anim.y == c->geom.y
				&& c->anim.width == c->geom.width
				&& c->anim.height == c->geom.height)
			continue;
		c->anim.x = step(c->anim.x, c->geom.x);
		c->anim.y = step(c->anim.y, c->geom.y);
		c->anim.width = step(c->anim.width, c->geom.width);
		c->anim.height = step(c->anim.height, c->geom.height);
		drawgeom(c);
		moving = 1;
	}
	return moving;
}

void
patclear(Patterns *p)
{
	while (p->n)
		regfree(&p->re[--p->n]);
	free(p->re);
	p->re = NULL;
}

static int
patmatch(const Patterns *p, Client *c)
{
	const char *appid = client_get_appid(c), *title = client_get_title(c);
	size_t i;

	for (i = 0; i < p->n; i++) {
		if ((appid && regexec(&p->re[i], appid, 0, NULL, 0) == 0)
				|| (title && regexec(&p->re[i], title, 0, NULL, 0) == 0))
			return 1;
	}
	return 0;
}

/* 1.0 means leave it alone, which is also what happens with no config. */
static float
clientopacity(Client *c, int focused)
{
	/* the lists decide who fades at all, focus only how much */
	if (patmatch(&opaque, c))
		return 1.0f;
	if (translucent.n && !patmatch(&translucent, c))
		return 1.0f;
	return focused ? active_opacity : inactive_opacity;
}

static void
setbufferopacity(struct wlr_scene_buffer *buf, int sx, int sy, void *data)
{
	float o = *(float *)data;
	pixman_region32_t none;

	wlr_scene_buffer_set_opacity(buf, o);

	/* an opaque region is blitted, not blended, so opacity would be ignored.
	 * The scene rebuilds it every commit, so this lasts one frame. */
	if (o < 1.0f) {
		pixman_region32_init(&none);
		wlr_scene_buffer_set_opaque_region(buf, &none);
		pixman_region32_fini(&none);
	}
}

void
applyopacity(Client *c, int focused)
{
	float o = clientopacity(c, focused);
	if (c->scene_surface)
		wlr_scene_node_for_each_buffer(&c->scene_surface->node,
				setbufferopacity, &o);
}
