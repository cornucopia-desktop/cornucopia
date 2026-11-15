/* See LICENSE file for copyright and license details. */
#include <lauxlib.h>

#include "oranger.h"
#include "client.h"

#define LUASTEPS 2000000 /* generous for geometry, fatal for a loop */

/* fixed, because a monitor holds a const Layout * into it */
Layout lualayouts[MAXLUALAYOUTS];
char lualayoutnames[MAXLUALAYOUTS][32];
int lualayoutrefs[MAXLUALAYOUTS];
int nlualayouts;
int inlayout;

void
arrange(Monitor *m)
{
	Client *c;

	if (!m->wlr_output->enabled)
		return;

	wl_list_for_each(c, &clients, link) {
		if (c->mon == m) {
			wlr_scene_node_set_enabled(&c->scene->node, VISIBLEON(c, m));
			client_set_suspended(c, !VISIBLEON(c, m));
		}
	}

	wlr_scene_node_set_enabled(&m->fullscreen_bg->node,
			(c = focustop(m)) && c->isfullscreen);

	strncpy(m->ltsymbol, m->lt[m->sellt]->symbol, LENGTH(m->ltsymbol));

	/* We move all clients (except fullscreen and unmanaged) to LyrTile while
	 * in floating layout to avoid "real" floating clients be always on top */
	wl_list_for_each(c, &clients, link) {
		if (c->mon != m || c->scene->node.parent == layers[LyrFS])
			continue;

		wlr_scene_node_reparent(&c->scene->node,
				(!m->lt[m->sellt]->arrange && c->isfloating)
						? layers[LyrTile]
						: (m->lt[m->sellt]->arrange && c->isfloating)
								? layers[LyrFloat]
								: c->scene->node.parent);
	}

	if (m->lt[m->sellt]->arrange)
		m->lt[m->sellt]->arrange(m);
	motionnotify(0, NULL, 0, 0, 0, 0);
	checkidleinhibitor(NULL);
}

void
focusstack(const Arg *arg)
{
	/* Focus the next or previous client (in tiling order) on selmon */
	Client *c, *sel = focustop(selmon);
	if (!sel || (sel->isfullscreen && !client_has_children(sel)))
		return;
	if (arg->i > 0) {
		wl_list_for_each(c, &sel->link, link) {
			if (&c->link == &clients)
				continue; /* wrap past the sentinel node */
			if (VISIBLEON(c, selmon))
				break; /* found it */
		}
	} else {
		wl_list_for_each_reverse(c, &sel->link, link) {
			if (&c->link == &clients)
				continue; /* wrap past the sentinel node */
			if (VISIBLEON(c, selmon))
				break; /* found it */
		}
	}
	/* If only one client is visible on selmon, then c == sel */
	focusclient(c, 1);
}

void
incnmaster(const Arg *arg)
{
	if (!arg || !selmon)
		return;
	selmon->nmaster = MAX(selmon->nmaster + arg->i, 0);
	arrange(selmon);
}

/* half a gap off each side; applied to the area and again to each window,
 * so window-to-window and window-to-edge both come to gappx */
static struct wlr_box
gapped(struct wlr_box b)
{
	int half = gappx / 2;

	b.x += half;
	b.y += half;
	b.width = MAX(1, b.width - gappx);
	b.height = MAX(1, b.height - gappx);
	return b;
}

void
monocle(Monitor *m)
{
	Client *c;
	int n = 0;

	wl_list_for_each(c, &clients, link) {
		if (!VISIBLEON(c, m) || c->isfloating || c->isfullscreen)
			continue;
		resize(c, gapped(gapped(m->w)), 0);
		n++;
	}
	if (n)
		snprintf(m->ltsymbol, LENGTH(m->ltsymbol), "[%d]", n);
	if ((c = focustop(m)))
		wlr_scene_node_raise_to_top(&c->scene->node);
}

void
setlayout(const Arg *arg)
{
	Client *c;

	if (!selmon)
		return;
	if (!arg || !arg->v || arg->v != selmon->lt[selmon->sellt])
		selmon->sellt ^= 1;
	if (arg && arg->v)
		selmon->lt[selmon->sellt] = (Layout *)arg->v;
	strncpy(selmon->ltsymbol, selmon->lt[selmon->sellt]->symbol, LENGTH(selmon->ltsymbol));
	/* a tiling layout re-tiles what the user floated, not what a rule did */
	if (selmon->lt[selmon->sellt]->arrange) {
		wl_list_for_each(c, &clients, link)
			if (c->mon == selmon && c->isfloating && !c->rulefloat)
				setfloating(c, 0);
	}
	arrange(selmon);
	printstatus();
}

/* arg > 1.0 will set mfact absolutely */
void
setmfact(const Arg *arg)
{
	float f;

	if (!arg || !selmon || !selmon->lt[selmon->sellt]->arrange)
		return;
	f = arg->f < 1.0f ? arg->f + selmon->mfact : arg->f - 1.0f;
	if (f < 0.1 || f > 0.9)
		return;
	selmon->mfact = f;
	arrange(selmon);
}

void
tile(Monitor *m)
{
	unsigned int mw, my, ty;
	int i, n = 0;
	Client *c;
	/* running totals use the ungapped box, not c->geom */
	struct wlr_box wa = gapped(m->w);

	wl_list_for_each(c, &clients, link)
		if (VISIBLEON(c, m) && !c->isfloating && !c->isfullscreen)
			n++;
	if (n == 0)
		return;

	if (n > m->nmaster)
		mw = m->nmaster ? (int)roundf(wa.width * m->mfact) : 0;
	else
		mw = wa.width;
	i = my = ty = 0;
	wl_list_for_each(c, &clients, link) {
		if (!VISIBLEON(c, m) || c->isfloating || c->isfullscreen)
			continue;
		if (i < m->nmaster) {
			struct wlr_box b = {.x = wa.x, .y = wa.y + my, .width = mw,
				.height = (wa.height - my) / (MIN(n, m->nmaster) - i)};
			resize(c, gapped(b), 0);
			my += b.height;
		} else {
			struct wlr_box b = {.x = wa.x + mw, .y = wa.y + ty,
				.width = wa.width - mw, .height = (wa.height - ty) / (n - i)};
			resize(c, gapped(b), 0);
			ty += b.height;
		}
		i++;
	}
}

void
togglefloating(const Arg *arg)
{
	Client *sel = focustop(selmon);
	/* return if fullscreen */
	if (sel && !sel->isfullscreen)
		setfloating(sel, !sel->isfloating);
}

void
togglefullscreen(const Arg *arg)
{
	Client *sel = focustop(selmon);
	if (sel)
		setfullscreen(sel, !sel->isfullscreen);
}

void
zoom(const Arg *arg)
{
	Client *c, *sel = focustop(selmon);

	if (!sel || !selmon || !selmon->lt[selmon->sellt]->arrange || sel->isfloating)
		return;

	/* Search for the first tiled window that is not sel, marking sel as
	 * NULL if we pass it along the way */
	wl_list_for_each(c, &clients, link) {
		if (VISIBLEON(c, selmon) && !c->isfloating) {
			if (c != sel)
				break;
			sel = NULL;
		}
	}

	/* Return if no other tiled window was found */
	if (&c->link == &clients)
		return;

	/* If we passed sel, move c to the front; otherwise, move sel to the
	 * front */
	if (!sel)
		sel = c;
	wl_list_remove(&sel->link);
	wl_list_insert(&clients, &sel->link);

	focusclient(sel, 1);
	arrange(selmon);
}

/* stops a layout that never returns; that layout falls back to tile */
static void
luawatchdog(lua_State *S, lua_Debug *ar)
{
	lua_sethook(S, NULL, 0, 0);
	luaL_error(S, "layout ran for %d steps without finishing", LUASTEPS);
}

void
luaarrange(Monitor *m)
{
	const Layout *lt = m->lt[m->sellt];
	Client *c;
	int idx = (int)(lt - lualayouts), n = 0;

	if (idx < 0 || idx >= nlualayouts || !L)
		return;
	if (lualayoutrefs[idx] == LUA_NOREF) {
		tile(m);   /* the config went away under us */
		return;
	}

	lua_rawgeti(L, LUA_REGISTRYINDEX, lualayoutrefs[idx]);
	lua_newtable(L);                                  /* ctx */
	pushmonitor(L, m);           lua_setfield(L, -2, "monitor");
	pushclient(L, focustop(m));  lua_setfield(L, -2, "focused");
	lua_pushinteger(L, m->w.x);       lua_setfield(L, -2, "x");
	lua_pushinteger(L, m->w.y);       lua_setfield(L, -2, "y");
	lua_pushinteger(L, m->w.width);   lua_setfield(L, -2, "width");
	lua_pushinteger(L, m->w.height);  lua_setfield(L, -2, "height");
	lua_pushinteger(L, m->nmaster);   lua_setfield(L, -2, "nmaster");
	lua_pushnumber(L, m->mfact);      lua_setfield(L, -2, "mfact");

	/* Exactly what tile() iterates: visible, tiled, not fullscreen. */
	lua_newtable(L);
	wl_list_for_each(c, &clients, link) {
		if (!VISIBLEON(c, m) || c->isfloating || c->isfullscreen)
			continue;
		pushclient(L, c);
		lua_rawseti(L, -2, ++n);
	}
	lua_setfield(L, -2, "clients");

	lua_sethook(L, luawatchdog, LUA_MASKCOUNT, LUASTEPS);
	inlayout = 1;
	if (lua_pcall(L, 1, 0, 0) != LUA_OK) {
		inlayout = 0;
		lua_sethook(L, NULL, 0, 0);
		fprintf(stderr, "oranger: layout '%s': %s\n", lualayoutnames[idx],
				lua_tostring(L, -1));
		lua_pop(L, 1);
		/* stop calling it, or it fills the log every frame */
		luadrop(lualayoutrefs[idx]);
		lualayoutrefs[idx] = LUA_NOREF;
		tile(m);
		return;
	}
	inlayout = 0;
	lua_sethook(L, NULL, 0, 0);
}
