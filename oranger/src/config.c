/* See LICENSE file for copyright and license details. */
#include <unistd.h>
#include <lauxlib.h>
#include <lualib.h>

#include "oranger.h"
#include "client.h"

#define CLIENT_MT   "oranger.client"
#define MONITOR_MT  "oranger.monitor"
#define DISPATCH_MT "oranger.dispatch"
/* where the shipped oranger.lua lands; the Makefile passes it from PREFIX */
#ifndef SYSCONF
#define SYSCONF     "/usr/local/share/oranger"
#endif
#define SYSCONFIG   SYSCONF "/oranger.lua"

/* an action with its argument already coerced */
typedef struct {
	const Action *a;
	Arg arg;
} Dispatch;

lua_State *L;

static int basemods = LUA_NOREF;  /* package.loaded as luaL_openlibs left it */

void
luacall(int ref)
{
	if (!L || ref == LUA_NOREF)
		return;
	lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
	if (lua_pcall(L, 0, 0, 0) != LUA_OK) {
		fprintf(stderr, "oranger: %s\n", lua_tostring(L, -1));
		lua_pop(L, 1);
	}
}

void
luadrop(int ref)
{
	if (L && ref != LUA_NOREF)
		luaL_unref(L, LUA_REGISTRYINDEX, ref);
}

/* a Lua window is a pointer, checked against the list on every access so a
 * stale one errors instead of reading freed memory */
static Client *
checkclient(lua_State *S, int idx)
{
	Client **p = luaL_checkudata(S, idx, CLIENT_MT), *c;

	wl_list_for_each(c, &clients, link)
		if (c == *p)
			return c;
	luaL_error(S, "that window is gone");
	return NULL;
}

void
pushclient(lua_State *S, Client *c)
{
	Client **p;

	if (!c) {
		lua_pushnil(S);
		return;
	}
	p = lua_newuserdatauv(S, sizeof(*p), 0);
	*p = c;
	luaL_setmetatable(S, CLIENT_MT);
}

static int
l_client_focus(lua_State *S)
{
	Client *c = checkclient(S, 1);
	if (c->mon)
		selmon = c->mon;
	focusclient(c, 1);
	return 0;
}

static int
l_client_kill(lua_State *S)
{
	client_send_close(checkclient(S, 1));
	return 0;
}

/* one resize for a whole rectangle, not four */
static int
l_client_place(lua_State *S)
{
	Client *c = checkclient(S, 1);
	struct wlr_box g;

	g.x = (int)luaL_checkinteger(S, 2);
	g.y = (int)luaL_checkinteger(S, 3);
	g.width = (int)luaL_checkinteger(S, 4);
	g.height = (int)luaL_checkinteger(S, 5);
	resize(c, g, 0);
	return 0;
}

/* off until the next arrange */
static int
l_client_hide(lua_State *S)
{
	Client *c = checkclient(S, 1);

	wlr_scene_node_set_enabled(&c->scene->node, 0);
	client_set_suspended(c, 1);
	return 0;
}

static int
l_client_raise(lua_State *S)
{
	wlr_scene_node_raise_to_top(&checkclient(S, 1)->scene->node);
	return 0;
}

/* every push makes a new handle, so compare what they point at */
static int
l_handle_eq(lua_State *S)
{
	void **a = lua_touserdata(S, 1), **b = lua_touserdata(S, 2);
	int same = lua_getmetatable(S, 1) && lua_getmetatable(S, 2)
			&& lua_rawequal(S, -1, -2);

	lua_pushboolean(S, same && *a == *b);
	return 1;
}

static int
l_client_tostring(lua_State *S)
{
	Client *c = checkclient(S, 1);
	lua_pushfstring(S, "window(%s: %s)", client_get_appid(c), client_get_title(c));
	return 1;
}

static int
l_client_index(lua_State *S)
{
	Client *c = checkclient(S, 1);
	const char *k = luaL_checkstring(S, 2);

	/* the ext-foreign-toplevel id */
	if (!strcmp(k, "id"))         lua_pushstring(S, c->foreign ? c->foreign->identifier : NULL);
	else if (!strcmp(k, "appid")) lua_pushstring(S, client_get_appid(c));
	else if (!strcmp(k, "title")) lua_pushstring(S, client_get_title(c));
	else if (!strcmp(k, "tags"))  lua_pushinteger(S, c->tags);
	else if (!strcmp(k, "floating"))   lua_pushboolean(S, c->isfloating);
	else if (!strcmp(k, "fullscreen")) lua_pushboolean(S, c->isfullscreen);
	else if (!strcmp(k, "urgent"))     lua_pushboolean(S, c->isurgent);
	else if (!strcmp(k, "x"))      lua_pushinteger(S, c->geom.x);
	else if (!strcmp(k, "y"))      lua_pushinteger(S, c->geom.y);
	else if (!strcmp(k, "width"))  lua_pushinteger(S, c->geom.width);
	else if (!strcmp(k, "height")) lua_pushinteger(S, c->geom.height);
	else if (!strcmp(k, "focused")) lua_pushboolean(S, c == focustop(selmon));
	else if (!strcmp(k, "visible")) lua_pushboolean(S, VISIBLEON(c, c->mon));
	else if (!strcmp(k, "monitor"))
		lua_pushstring(S, c->mon ? c->mon->wlr_output->name : NULL);
	else if (!strcmp(k, "borderpx")) lua_pushinteger(S, c->bw);
	else if (!strcmp(k, "focus")) lua_pushcfunction(S, l_client_focus);
	else if (!strcmp(k, "kill"))  lua_pushcfunction(S, l_client_kill);
	else if (!strcmp(k, "place")) lua_pushcfunction(S, l_client_place);
	else if (!strcmp(k, "hide"))  lua_pushcfunction(S, l_client_hide);
	else if (!strcmp(k, "raise")) lua_pushcfunction(S, l_client_raise);
	else lua_pushnil(S);
	return 1;
}

static int
l_client_newindex(lua_State *S)
{
	Client *c = checkclient(S, 1);
	const char *k = luaL_checkstring(S, 2);
	struct wlr_box g = c->geom;

	if (!strcmp(k, "tags")) {
		c->tags = (uint32_t)luaL_checkinteger(S, 3);
		focusclient(focustop(selmon), 1);
		arrange(c->mon);
		printstatus();
		return 0;
	}
	if (!strcmp(k, "floating")) {
		setfloating(c, lua_toboolean(S, 3));
		return 0;
	}
	if (!strcmp(k, "fullscreen")) {
		setfullscreen(c, lua_toboolean(S, 3));
		return 0;
	}
	if (!strcmp(k, "borderpx")) {
		c->bw = (unsigned int)luaL_checkinteger(S, 3);
		resize(c, c->geom, 0);
		return 0;
	}
	if (!strcmp(k, "bordercolor")) {
		float col[4];
		tocolor(S, 3, col);
		client_set_border_color(c, col);
		return 0;
	}
	/* geometry only holds while the window floats */
	if (!strcmp(k, "x"))           g.x = (int)luaL_checkinteger(S, 3);
	else if (!strcmp(k, "y"))      g.y = (int)luaL_checkinteger(S, 3);
	else if (!strcmp(k, "width"))  g.width = (int)luaL_checkinteger(S, 3);
	else if (!strcmp(k, "height")) g.height = (int)luaL_checkinteger(S, 3);
	else return luaL_error(S, "a window has no '%s' to set", k);

	resize(c, g, 1);
	return 0;
}

static int
l_focused(lua_State *S)
{
	pushclient(S, focustop(selmon));
	return 1;
}

/* every window, in tiling order */
static int
l_clients(lua_State *S)
{
	Client *c;
	int n = 0;

	lua_newtable(S);
	wl_list_for_each(c, &clients, link) {
		pushclient(S, c);
		lua_rawseti(S, -2, ++n);
	}
	return 1;
}

/* a handle, not a snapshot, so nmaster and mfact can be set outright */
static Monitor *
checkmonitor(lua_State *S, int idx)
{
	Monitor **p = luaL_checkudata(S, idx, MONITOR_MT), *m;

	wl_list_for_each(m, &mons, link)
		if (m == *p)
			return m;
	luaL_error(S, "that monitor is gone");
	return NULL;
}

void
pushmonitor(lua_State *S, Monitor *m)
{
	Monitor **p;

	if (!m) {
		lua_pushnil(S);
		return;
	}
	p = lua_newuserdatauv(S, sizeof(*p), 0);
	*p = m;
	luaL_setmetatable(S, MONITOR_MT);
}

static int
l_monitor_index(lua_State *S)
{
	Monitor *m = checkmonitor(S, 1);
	const char *k = luaL_checkstring(S, 2);

	if (!strcmp(k, "name"))         lua_pushstring(S, m->wlr_output->name);
	else if (!strcmp(k, "tags"))    lua_pushinteger(S, m->tagset[m->seltags]);
	else if (!strcmp(k, "layout"))  lua_pushstring(S, m->lt[m->sellt]->name);
	else if (!strcmp(k, "nmaster")) lua_pushinteger(S, m->nmaster);
	else if (!strcmp(k, "mfact"))   lua_pushnumber(S, m->mfact);
	else if (!strcmp(k, "focused")) lua_pushboolean(S, m == selmon);
	else if (!strcmp(k, "x"))       lua_pushinteger(S, m->m.x);
	else if (!strcmp(k, "y"))       lua_pushinteger(S, m->m.y);
	else if (!strcmp(k, "width"))   lua_pushinteger(S, m->m.width);
	else if (!strcmp(k, "height"))  lua_pushinteger(S, m->m.height);
	/* the window area: the monitor minus layer-shell struts */
	else if (!strcmp(k, "wx"))      lua_pushinteger(S, m->w.x);
	else if (!strcmp(k, "wy"))      lua_pushinteger(S, m->w.y);
	else if (!strcmp(k, "wwidth"))  lua_pushinteger(S, m->w.width);
	else if (!strcmp(k, "wheight")) lua_pushinteger(S, m->w.height);
	else lua_pushnil(S);
	return 1;
}

static int
l_monitor_newindex(lua_State *S)
{
	Monitor *m = checkmonitor(S, 1);
	const char *k = luaL_checkstring(S, 2);

	if (!strcmp(k, "nmaster")) {
		m->nmaster = MAX(0, (int)luaL_checkinteger(S, 3));
	} else if (!strcmp(k, "mfact")) {
		float f = (float)luaL_checknumber(S, 3);
		m->mfact = f < 0.05f ? 0.05f : f > 0.95f ? 0.95f : f;
	} else {
		return luaL_error(S, "a monitor has no '%s' to set", k);
	}
	arrange(m);
	printstatus();
	return 0;
}

static int
l_monitor_tostring(lua_State *S)
{
	lua_pushfstring(S, "monitor(%s)", checkmonitor(S, 1)->wlr_output->name);
	return 1;
}

static int
l_monitor(lua_State *S)
{
	pushmonitor(S, selmon);
	return 1;
}

static int
l_monitors(lua_State *S)
{
	Monitor *m;
	int n = 0;

	lua_newtable(S);
	wl_list_for_each(m, &mons, link) {
		pushmonitor(S, m);
		lua_rawseti(S, -2, ++n);
	}
	return 1;
}

static int
l_arrange(lua_State *S)
{
	Monitor *m = lua_isnoneornil(S, 1) ? selmon : checkmonitor(S, 1);

	if (inlayout)
		return luaL_error(S, "a layout cannot arrange");
	if (m)
		arrange(m);
	return 0;
}

static int
l_layouts(lua_State *S)
{
	const Layout *l;
	int n = 0, i;

	lua_newtable(S);
	for (l = layouts; l < layouts + layoutcount; l++) {
		lua_pushstring(S, l->name);
		lua_rawseti(S, -2, ++n);
	}
	for (i = 0; i < nlualayouts; i++) {
		lua_pushstring(S, lualayoutnames[i]);
		lua_rawseti(S, -2, ++n);
	}
	return 1;
}

static int
l_monitor_rule(lua_State *S)
{
	const char *name = lua_isnoneornil(S, 1) ? "" : luaL_checkstring(S, 1);
	MonRule *grown;

	luaL_checktype(S, 2, LUA_TTABLE);
	if (strlen(name) >= sizeof(mrules->name))
		return luaL_error(S, "monitor name '%s' is too long", name);
	if (!(grown = realloc(mrules, (nmrules + 1) * sizeof(*mrules))))
		die("monitor_rule:");
	mrules = grown;
	strcpy(mrules[nmrules].name, name);
	lua_pushvalue(S, 2);
	mrules[nmrules].ref = luaL_ref(S, LUA_REGISTRYINDEX);
	nmrules++;
	return 0;
}

static int
l_env(lua_State *S)
{
	setenv(luaL_checkstring(S, 1), luaL_checkstring(S, 2), 1);
	return 0;
}

static int
l_window_rule(lua_State *S)
{
	WindowRule *r, *grown;
	const char *pat;

	luaL_checktype(S, 1, LUA_TTABLE);
	luaL_checktype(S, 2, LUA_TTABLE);
	if (!(grown = realloc(wrules, (nwrules + 1) * sizeof(*wrules))))
		die("window_rule:");
	wrules = grown;
	r = &wrules[nwrules];
	memset(r, 0, sizeof(*r));

	lua_pushvalue(S, 1);
	if (field(S, "class")) {
		pat = luaL_checkstring(S, -1);
		if (regcomp(&r->id, pat, REG_EXTENDED | REG_NOSUB))
			return luaL_error(S, "bad class pattern '%s'", pat);
		r->hasid = 1;
		lua_pop(S, 1);
	}
	if (field(S, "title")) {
		pat = luaL_checkstring(S, -1);
		if (regcomp(&r->title, pat, REG_EXTENDED | REG_NOSUB)) {
			if (r->hasid)
				regfree(&r->id);
			return luaL_error(S, "bad title pattern '%s'", pat);
		}
		r->hastitle = 1;
		lua_pop(S, 1);
	}
	lua_pop(S, 1);
	if (!r->hasid && !r->hastitle) {
		return luaL_error(S, "a window rule needs a class or a title to match");
	}

	lua_pushvalue(S, 2);
	r->ref = luaL_ref(S, LUA_REGISTRYINDEX);
	nwrules++;
	return 0;
}

static int
l_layout(lua_State *S)
{
	const char *name = luaL_checkstring(S, 1);
	int i;

	luaL_checktype(S, 2, LUA_TFUNCTION);
	for (i = 0; i < nlualayouts; i++)
		if (!strcmp(lualayoutnames[i], name))
			break;
	if (i == nlualayouts) {
		const Layout *l;
		for (l = layouts; l < layouts + layoutcount; l++)
			if (!strcmp(l->name, name))
				return luaL_error(S, "'%s' is a built-in layout", name);
		if (nlualayouts == MAXLUALAYOUTS)
			return luaL_error(S, "no room for more layouts");
		if (strlen(name) >= sizeof(lualayoutnames[0]))
			return luaL_error(S, "layout name '%s' is too long", name);
		strcpy(lualayoutnames[i], name);
		lualayouts[i].name = lualayoutnames[i];
		lualayouts[i].symbol = lualayoutnames[i];
		lualayouts[i].arrange = luaarrange;
		nlualayouts++;
	} else {
		luadrop(lualayoutrefs[i]);
	}
	lua_pushvalue(S, 2);
	lualayoutrefs[i] = luaL_ref(S, LUA_REGISTRYINDEX);
	return 0;
}

/* turn one Lua value into the Arg the action expects */
static int
coerce(lua_State *S, const Action *a, int idx, Arg *arg)
{
	const Layout *l;
	const char **argv;
	int n, i;

	switch (a->kind) {
	case ARG_NONE:
		*arg = (Arg){0};
		return 1;
	case ARG_I:
		arg->i = (int)luaL_checkinteger(S, idx);
		return 1;
	case ARG_UI:
		arg->ui = (uint32_t)luaL_checkinteger(S, idx);
		return 1;
	case ARG_TAG:
		/* counted from 1; 0 is all tags, negative the previous set */
		n = (int)luaL_checkinteger(S, idx);
		arg->ui = n < 0 ? 0 : n == 0 ? ~0u : (uint32_t)1 << (n - 1);
		return 1;
	case ARG_F:
		arg->f = (float)luaL_checknumber(S, idx);
		return 1;
	case ARG_LAYOUT:
		if (lua_isnoneornil(S, idx)) {
			*arg = (Arg){0};   /* no layout means toggle */
			return 1;
		}
		{
			const char *want = luaL_checkstring(S, idx);
			for (l = layouts; l < layouts + layoutcount; l++) {
				if (!strcmp(l->name, want)) {
					arg->v = l;
					return 1;
				}
			}
			for (i = 0; i < nlualayouts; i++) {
				if (!strcmp(lualayoutnames[i], want)) {
					arg->v = &lualayouts[i];
					return 1;
				}
			}
		}
		return luaL_error(S, "no layout named '%s'", lua_tostring(S, idx));
	case ARG_CMD:
		/* a string goes through a shell; a table is a literal argv */
		if (lua_istable(S, idx)) {
			n = (int)lua_rawlen(S, idx);
			argv = keep(calloc(n + 1, sizeof(*argv)));
			for (i = 0; i < n; i++) {
				lua_rawgeti(S, idx, i + 1);
				argv[i] = keep(strdup(luaL_checkstring(S, -1)));
				lua_pop(S, 1);
			}
		} else {
			argv = keep(calloc(4, sizeof(*argv)));
			argv[0] = "/bin/sh";
			argv[1] = "-c";
			argv[2] = keep(strdup(luaL_checkstring(S, idx)));
		}
		arg->v = argv;
		return 1;
	}
	return luaL_error(S, "unknown argument kind");
}

/* calling a dispatcher runs it, so a Lua bind can chain several */
static int
l_dispatch_call(lua_State *S)
{
	Dispatch *d = luaL_checkudata(S, 1, DISPATCH_MT);
	d->a->func(&d->arg);
	return 0;
}

static int
l_dispatch(lua_State *S)
{
	const Action *a = lua_touserdata(S, lua_upvalueindex(1));
	Dispatch *d;
	Arg arg;

	/* coerce first: the new userdata would land at index 1 */
	coerce(S, a, 1, &arg);
	d = lua_newuserdatauv(S, sizeof(*d), 0);
	d->a = a;
	d->arg = arg;
	luaL_setmetatable(S, DISPATCH_MT);
	return 1;
}

/* "#rrggbb", "#rrggbbaa", or an integer 0xRRGGBBAA */
int
tocolor(lua_State *S, int idx, float out[4])
{
	unsigned long v;
	const char *h;
	char *end;
	size_t n;

	if (lua_isnumber(S, idx)) {
		v = (unsigned long)lua_tointeger(S, idx);
		n = 8;
	} else {
		h = luaL_checkstring(S, idx);
		if (*h == '#')
			h++;
		n = strlen(h);
		if (n != 6 && n != 8)
			return luaL_error(S, "color '%s' is not #rrggbb or #rrggbbaa", h);
		v = strtoul(h, &end, 16);
		if (*end)
			return luaL_error(S, "color '%s' is not hex", h);
		if (n == 6)
			v = (v << 8) | 0xff;
	}
	out[0] = ((v >> 24) & 0xff) / 255.0f;
	out[1] = ((v >> 16) & 0xff) / 255.0f;
	out[2] = ((v >> 8) & 0xff) / 255.0f;
	out[3] = (v & 0xff) / 255.0f;
	return 1;
}

/* push one field of the table on top of the stack, if it is there */
int
field(lua_State *S, const char *k)
{
	if (lua_getfield(S, -1, k) == LUA_TNIL) {
		lua_pop(S, 1);
		return 0;
	}
	return 1;
}

static void
getbool(lua_State *S, const char *k, int *out)
{
	if (field(S, k)) {
		*out = lua_toboolean(S, -1);
		lua_pop(S, 1);
	}
}

static void
getint(lua_State *S, const char *k, int *out)
{
	if (field(S, k)) {
		*out = (int)luaL_checkinteger(S, -1);
		lua_pop(S, 1);
	}
}

static void
getcolor(lua_State *S, const char *k, float out[4])
{
	if (field(S, k)) {
		tocolor(S, -1, out);
		lua_pop(S, 1);
	}
}

/* a libinput enum, read as a word */
static void
getenum(lua_State *S, const char *k, const char *names[], const int vals[], void *out)
{
	const char *v;
	int i;

	if (!field(S, k))
		return;
	v = luaL_checkstring(S, -1);
	for (i = 0; names[i]; i++) {
		if (!strcmp(names[i], v)) {
			*(int *)out = vals[i];
			lua_pop(S, 1);
			return;
		}
	}
	luaL_error(S, "'%s' is not a valid %s", v, k);
}

/* extended regexes on app-id or title; a bad one is skipped, not fatal */
static void
patload(lua_State *S, const char *key, Patterns *p)
{
	const char *src;
	regex_t *grown;
	int n, i;

	patclear(p);
	if (!field(S, key))
		return;
	luaL_checktype(S, -1, LUA_TTABLE);
	n = (int)lua_rawlen(S, -1);
	if (n && !(p->re = calloc(n, sizeof(*p->re))))
		die("patload:");
	for (i = 0; i < n; i++) {
		lua_rawgeti(S, -1, i + 1);
		src = luaL_checkstring(S, -1);
		if (regcomp(&p->re[p->n], src, REG_EXTENDED | REG_NOSUB) == 0)
			p->n++;
		else
			fprintf(stderr, "oranger: %s: bad pattern '%s', skipped\n", key, src);
		lua_pop(S, 1);
	}
	lua_pop(S, 1);
	grown = realloc(p->re, (p->n ? p->n : 1) * sizeof(*p->re));
	if (grown)
		p->re = grown;
}

static void
applypointers(void)
{
	size_t i;
	for (i = 0; i < npointers; i++)
		createpointer(pointers[i]);
}

/* a reload re-applies colors, border width and opacity to every client */
static void
applyclients(void)
{
	Client *c, *sel = focustop(selmon);
	Monitor *m;

	wl_list_for_each(c, &clients, link) {
		/* fullscreen and unmanaged clients have no border */
		if (!client_is_unmanaged(c) && !c->isfullscreen)
			c->bw = borderpx;
		drawgeom(c);
		client_set_border_color(c, c == sel ? focuscolor
				: c->isurgent ? urgentcolor : bordercolor);
		applyopacity(c, c == sel);
	}
	wl_list_for_each(m, &mons, link)
		arrange(m);
	if (root_bg)
		wlr_scene_rect_set_color(root_bg, rootcolor);
}

static void
getxkb(lua_State *S, const char *k, const char **into)
{
	if (field(S, k)) {
		*into = keep(strdup(luaL_checkstring(S, -1)));
		lua_pop(S, 1);
	}
}

static void
applykeymap(void)
{
	struct xkb_context *ctx;
	struct xkb_keymap *km;

	if (!kb_group)
		return;
	if (!(ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS)))
		return;
	if ((km = xkb_keymap_new_from_names(ctx, &xkb_rules, XKB_KEYMAP_COMPILE_NO_FLAGS))) {
		wlr_keyboard_set_keymap(&kb_group->wlr_group->keyboard, km);
		xkb_keymap_unref(km);
	} else {
		fprintf(stderr, "oranger: bad xkb rules, keeping the old keymap\n");
	}
	xkb_context_unref(ctx);
	wlr_keyboard_set_repeat_info(&kb_group->wlr_group->keyboard,
			repeat_rate, repeat_delay);
}

static int
l_config(lua_State *S)
{
	static const char *scrollnames[] = {"none", "two_finger", "edge", "on_button_down", NULL};
	static const int scrollvals[] = {LIBINPUT_CONFIG_SCROLL_NO_SCROLL,
			LIBINPUT_CONFIG_SCROLL_2FG, LIBINPUT_CONFIG_SCROLL_EDGE,
			LIBINPUT_CONFIG_SCROLL_ON_BUTTON_DOWN};
	static const char *clicknames[] = {"none", "button_areas", "clickfinger", NULL};
	static const int clickvals[] = {LIBINPUT_CONFIG_CLICK_METHOD_NONE,
			LIBINPUT_CONFIG_CLICK_METHOD_BUTTON_AREAS,
			LIBINPUT_CONFIG_CLICK_METHOD_CLICKFINGER};
	static const char *accelnames[] = {"flat", "adaptive", NULL};
	static const int accelvals[] = {LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT,
			LIBINPUT_CONFIG_ACCEL_PROFILE_ADAPTIVE};
	static const char *mapnames[] = {"lrm", "lmr", NULL};
	static const int mapvals[] = {LIBINPUT_CONFIG_TAP_MAP_LRM, LIBINPUT_CONFIG_TAP_MAP_LMR};
	int n;

	luaL_checktype(S, 1, LUA_TTABLE);

	if (field(S, "general")) {
		n = (int)borderpx;
		getint(S, "border_size", &n);
		borderpx = n < 0 ? 0 : (unsigned int)n;
		getint(S, "gaps", &gappx);
		if (gappx < 0)
			gappx = 0;
		lua_pop(S, 1);
	}
	if (field(S, "animation")) {
		getbool(S, "enabled", &anim_enabled);
		getint(S, "divisor", &anim_divisor);
		getint(S, "snap", &anim_snap);
		if (anim_divisor < 1)
			anim_divisor = 1;
		if (anim_snap < 1)
			anim_snap = 1;
		lua_pop(S, 1);
	}
	if (field(S, "decoration")) {
		if (field(S, "active_opacity")) {
			active_opacity = (float)luaL_checknumber(S, -1);
			lua_pop(S, 1);
		}
		if (field(S, "inactive_opacity")) {
			inactive_opacity = (float)luaL_checknumber(S, -1);
			lua_pop(S, 1);
		}
		patload(S, "opaque", &opaque);
		patload(S, "translucent", &translucent);
		lua_pop(S, 1);
	}
	if (field(S, "colors")) {
		getcolor(S, "focus", focuscolor);
		getcolor(S, "border", bordercolor);
		getcolor(S, "urgent", urgentcolor);
		getcolor(S, "root", rootcolor);
		lua_pop(S, 1);
	}
	if (field(S, "input")) {
		getint(S, "repeat_rate", &repeat_rate);
		getint(S, "repeat_delay", &repeat_delay);
		getbool(S, "follow_mouse", &sloppyfocus);
		getxkb(S, "kb_layout", &xkb_rules.layout);
		getxkb(S, "kb_variant", &xkb_rules.variant);
		getxkb(S, "kb_model", &xkb_rules.model);
		getxkb(S, "kb_options", &xkb_rules.options);
		if (field(S, "touchpad")) {
			getbool(S, "tap", &tap_to_click);
			getbool(S, "tap_and_drag", &tap_and_drag);
			getbool(S, "drag_lock", &drag_lock);
			getbool(S, "natural_scroll", &natural_scrolling);
			getbool(S, "dwt", &disable_while_typing);
			getbool(S, "left_handed", &left_handed);
			getbool(S, "middle_emulation", &middle_button_emulation);
			getenum(S, "scroll_method", scrollnames, scrollvals, &scroll_method);
			getenum(S, "click_method", clicknames, clickvals, &click_method);
			getenum(S, "accel_profile", accelnames, accelvals, &accel_profile);
			getenum(S, "tap_button_map", mapnames, mapvals, &button_map);
			if (field(S, "accel_speed")) {
				accel_speed = luaL_checknumber(S, -1);
				lua_pop(S, 1);
			}
			lua_pop(S, 1);
		}
		lua_pop(S, 1);
	}
	return 0;
}

static int
l_bind(lua_State *S)
{
	const char *spec = luaL_checkstring(S, 1);
	Dispatch *d;
	uint32_t mod;
	xkb_keysym_t sym;
	int at, ref;

	/* the description at 2 may be left out, so the dispatcher or function
	 * is at 2 or 3 */
	at = (lua_isfunction(S, 2) || luaL_testudata(S, 2, DISPATCH_MT)) ? 2 : 3;

	if (!parsekey(spec, &mod, &sym))
		return luaL_error(S, "cannot parse key '%s'", spec);

	if (lua_isfunction(S, at)) {
		lua_pushvalue(S, at);
		ref = luaL_ref(S, LUA_REGISTRYINDEX);
		bindremove(mod, sym);
		bindadd(mod, sym, NULL, (Arg){.i = ref});
		return 0;
	}
	d = luaL_checkudata(S, at, DISPATCH_MT);
	bindremove(mod, sym);
	bindadd(mod, sym, d->a->name, d->arg);
	return 0;
}

static int
l_unbind(lua_State *S)
{
	const char *spec = luaL_checkstring(S, 1);
	uint32_t mod;
	xkb_keysym_t sym;

	if (!parsekey(spec, &mod, &sym))
		return luaL_error(S, "cannot parse key '%s'", spec);
	bindremove(mod, sym);
	return 0;
}

/* anything added to package.loaded after this was require()d by the config */
static void
basemodssnap(void)
{
	int snap, loaded;

	lua_newtable(L);
	snap = lua_gettop(L);
	lua_getglobal(L, "package");
	lua_getfield(L, -1, "loaded");
	loaded = lua_gettop(L);

	lua_pushnil(L);
	while (lua_next(L, loaded)) {
		lua_pop(L, 1);            /* the module; its name stays for lua_next */
		lua_pushvalue(L, -1);
		lua_pushboolean(L, 1);
		lua_rawset(L, snap);
	}
	lua_settop(L, snap);
	basemods = luaL_ref(L, LUA_REGISTRYINDEX);
}

/* the Lua state outlives a reload, so a require()d file such as a theme
 * would otherwise never be read again */
static void
usermodsclear(void)
{
	int base, loaded;

	if (!L || basemods == LUA_NOREF)
		return;

	lua_rawgeti(L, LUA_REGISTRYINDEX, basemods);
	base = lua_gettop(L);
	lua_getglobal(L, "package");
	lua_getfield(L, -1, "loaded");
	loaded = lua_gettop(L);

	lua_pushnil(L);
	while (lua_next(L, loaded)) {
		lua_pop(L, 1);
		lua_pushvalue(L, -1);
		lua_rawget(L, base);
		if (lua_isnil(L, -1)) {
			lua_pop(L, 1);
			lua_pushvalue(L, -1);
			lua_pushnil(L);
			lua_rawset(L, loaded);
		} else {
			lua_pop(L, 1);
		}
	}
	lua_settop(L, base - 1);
}

/* $XDG_CONFIG_HOME, or ~/.config; a relative value counts as unset */
static const char *
confighome(void)
{
	static char dir[512];
	const char *xdg = getenv("XDG_CONFIG_HOME"), *home = getenv("HOME");

	if (xdg && *xdg == '/')
		return xdg;
	snprintf(dir, sizeof(dir), "%s/.config", home ? home : "/root");
	return dir;
}

static void
scriptopen(void)
{
	const Action *a;
	char path[512];

	L = luaL_newstate();
	luaL_openlibs(L);
	basemodssnap();
	luaL_newmetatable(L, DISPATCH_MT);
	lua_pushcfunction(L, l_dispatch_call);
	lua_setfield(L, -2, "__call");
	lua_pop(L, 1);

	luaL_newmetatable(L, MONITOR_MT);
	lua_pushcfunction(L, l_monitor_index);    lua_setfield(L, -2, "__index");
	lua_pushcfunction(L, l_monitor_newindex); lua_setfield(L, -2, "__newindex");
	lua_pushcfunction(L, l_monitor_tostring); lua_setfield(L, -2, "__tostring");
	lua_pushcfunction(L, l_handle_eq);        lua_setfield(L, -2, "__eq");
	lua_pop(L, 1);

	luaL_newmetatable(L, CLIENT_MT);
	lua_pushcfunction(L, l_client_index);    lua_setfield(L, -2, "__index");
	lua_pushcfunction(L, l_client_newindex); lua_setfield(L, -2, "__newindex");
	lua_pushcfunction(L, l_client_tostring); lua_setfield(L, -2, "__tostring");
	lua_pushcfunction(L, l_handle_eq);       lua_setfield(L, -2, "__eq");
	lua_pop(L, 1);

	/* the user's directory, then the shipped one */
	snprintf(path, sizeof(path), "%s/oranger/?.lua;" SYSCONF "/?.lua",
			confighome());
	lua_getglobal(L, "package");
	lua_pushstring(L, path);
	lua_setfield(L, -2, "path");
	lua_pop(L, 1);

	lua_newtable(L);                            /* oranger */
	lua_pushcfunction(L, l_bind);
	lua_setfield(L, -2, "bind");
	lua_pushcfunction(L, l_unbind);
	lua_setfield(L, -2, "unbind");
	lua_pushcfunction(L, l_config);
	lua_setfield(L, -2, "config");
	lua_pushcfunction(L, l_focused);
	lua_setfield(L, -2, "focused");
	lua_pushcfunction(L, l_clients);
	lua_setfield(L, -2, "clients");
	lua_pushcfunction(L, l_monitor);
	lua_setfield(L, -2, "monitor");
	lua_pushcfunction(L, l_monitors);
	lua_setfield(L, -2, "monitors");
	lua_pushcfunction(L, l_layouts);
	lua_setfield(L, -2, "layouts");
	lua_pushcfunction(L, l_layout);
	lua_setfield(L, -2, "layout");
	lua_pushcfunction(L, l_arrange);
	lua_setfield(L, -2, "arrange");
	lua_pushcfunction(L, l_window_rule);
	lua_setfield(L, -2, "window_rule");
	lua_pushcfunction(L, l_monitor_rule);
	lua_setfield(L, -2, "monitor_rule");
	lua_pushcfunction(L, l_env);
	lua_setfield(L, -2, "env");

	lua_newtable(L);                            /* oranger.dsp */
	for (a = actions; a < actions + actioncount; a++) {
		lua_pushlightuserdata(L, (void *)a);
		lua_pushcclosure(L, l_dispatch, 1);
		lua_setfield(L, -2, a->name);
	}
	lua_setfield(L, -2, "dsp");
	lua_setglobal(L, "oranger");
}

/* loads into a fresh bind set and swaps it in only if the whole file ran */
static void
scriptload(void)
{
	const char *cfg = getenv("ORANGER_CONFIG");
	char path[512];
	Key *oldkeys = luakeys;
	size_t oldn = nluakeys, oldnowned = nowned;
	void **oldowned = owned;

	if (!cfg) {
		snprintf(path, sizeof(path), "%s/oranger/oranger.lua", confighome());
		cfg = path;
	}
	if (access(cfg, R_OK) != 0) {
		if (access(SYSCONFIG, R_OK) != 0) {
			fprintf(stderr, "oranger: no config at %s or %s, using defaults\n",
					cfg, SYSCONFIG);
			return;
		}
		fprintf(stderr, "oranger: no config at %s\n", cfg);
		cfg = SYSCONFIG;
	}

	luakeys = NULL;
	nluakeys = 0;
	owned = NULL;
	nowned = 0;

	usermodsclear();

	if (luaL_dofile(L, cfg) != LUA_OK) {
		fprintf(stderr, "oranger: %s\n", lua_tostring(L, -1));
		lua_pop(L, 1);
		bindclear();     /* whatever this attempt managed to build */
		wrulesclear();
		mrulesclear();
		luakeys = oldkeys;
		nluakeys = oldn;
		owned = oldowned;
		nowned = oldnowned;
		fprintf(stderr, "oranger: config not loaded, keeping %s\n",
				oldn ? "the previous binds" : "defaults");
		return;
	}

	while (oldn)
		if (!oldkeys[--oldn].action)
			luadrop(oldkeys[oldn].arg.i);
	while (oldnowned)
		free(oldowned[--oldnowned]);
	free(oldowned);
	free(oldkeys);
	fprintf(stderr, "oranger: %s, %zu binds\n", cfg, nluakeys);
	/* push the new settings onto what is already live */
	applyclients();
	applypointers();
	applykeymap();
}

void
reload(const Arg *arg)
{
	scriptload();
}

void
scriptsetup(void)
{
	scriptopen();
	scriptload();
}

void
scriptcleanup(void)
{
	wrulesclear();
	mrulesclear();
	patclear(&opaque);
	patclear(&translucent);
	if (L)
		lua_close(L);
	L = NULL;
	basemods = LUA_NOREF;
	bindclear();
}
