/* See LICENSE file for copyright and license details. */
#include "oranger.h"
#include "client.h"

WindowRule *wrules;
size_t nwrules;
MonRule *mrules;
size_t nmrules;

static void wrulesapply(Client *c);

void
applyrules(Client *c)
{
	/* rule matching */
	const char *appid, *title;
	uint32_t newtags = 0;
	int i;
	const Rule *r;
	Monitor *mon = selmon, *m;

	appid = client_get_appid(c);
	title = client_get_title(c);

	for (r = rules; r < rules + rulecount; r++) {
		if ((!r->title || strstr(title, r->title))
				&& (!r->id || strstr(appid, r->id))) {
			c->isfloating = r->isfloating;
			newtags |= r->tags;
			i = 0;
			wl_list_for_each(m, &mons, link) {
				if (r->monitor == i++)
					mon = m;
			}
		}
	}

	c->isfloating |= client_is_float_type(c);
	/* so setlayout can tell this float from one the user made */
	c->rulefloat = c->isfloating;
	setmon(c, mon, newtags);
	wrulesapply(c); /* last, because setmon overwrites bw and tags */
}

void
mrulesclear(void)
{
	while (nmrules)
		luadrop(mrules[--nmrules].ref);
	free(mrules);
	mrules = NULL;
}

/* returns the scale to set, or 0 to leave it */
float
mrulesapply(Monitor *m, const char *name)
{
	float scale = 0;
	size_t i;

	for (i = 0; i < nmrules; i++) {
		if (mrules[i].name[0] && !strstr(name, mrules[i].name))
			continue;
		lua_rawgeti(L, LUA_REGISTRYINDEX, mrules[i].ref);
		if (field(L, "mfact"))   { m->mfact = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
		if (field(L, "nmaster")) { m->nmaster = (int)lua_tointeger(L, -1); lua_pop(L, 1); }
		if (field(L, "x"))       { m->m.x = (int)lua_tointeger(L, -1); lua_pop(L, 1); }
		if (field(L, "y"))       { m->m.y = (int)lua_tointeger(L, -1); lua_pop(L, 1); }
		if (field(L, "scale"))   { scale = (float)lua_tonumber(L, -1); lua_pop(L, 1); }
		if (field(L, "layout")) {
			const char *want = lua_tostring(L, -1);
			const Layout *l;
			int j;
			for (l = layouts; l < layouts + layoutcount; l++)
				if (!strcmp(l->name, want))
					m->lt[0] = l;
			for (j = 0; j < nlualayouts; j++)
				if (!strcmp(lualayoutnames[j], want))
					m->lt[0] = &lualayouts[j];
			lua_pop(L, 1);
		}
		lua_pop(L, 1);
	}
	return scale;
}

void
wrulesclear(void)
{
	while (nwrules) {
		nwrules--;
		if (wrules[nwrules].hasid)
			regfree(&wrules[nwrules].id);
		if (wrules[nwrules].hastitle)
			regfree(&wrules[nwrules].title);
		luadrop(wrules[nwrules].ref);
	}
	free(wrules);
	wrules = NULL;
}

static void
wrulesapply(Client *c)
{
	const char *appid = client_get_appid(c), *title = client_get_title(c);
	size_t i;
	int v, moved = 0;

	for (i = 0; i < nwrules; i++) {
		WindowRule *r = &wrules[i];
		if (r->hasid && (!appid || regexec(&r->id, appid, 0, NULL, 0)))
			continue;
		if (r->hastitle && (!title || regexec(&r->title, title, 0, NULL, 0)))
			continue;

		lua_rawgeti(L, LUA_REGISTRYINDEX, r->ref);
		if (field(L, "tags")) {
			v = (int)lua_tointeger(L, -1);
			c->tags = v <= 0 ? c->tags : (uint32_t)1 << (v - 1);
			moved = 1;
			lua_pop(L, 1);
		}
		/* "tile = true" and "floating = false" mean the same */
		if (field(L, "floating")) {
			setfloating(c, lua_toboolean(L, -1));
			lua_pop(L, 1);
		}
		if (field(L, "tile")) {
			setfloating(c, !lua_toboolean(L, -1));
			lua_pop(L, 1);
		}
		if (field(L, "borderpx")) {
			c->bw = (unsigned int)lua_tointeger(L, -1);
			moved = 1;
			lua_pop(L, 1);
		}
		if (field(L, "bordercolor")) {
			float col[4];
			tocolor(L, -1, col);
			client_set_border_color(c, col);
			lua_pop(L, 1);
		}
		lua_pop(L, 1);
	}
	if (moved && c->mon) {
		c->rulefloat = c->isfloating;
		arrange(c->mon);
		printstatus();
	}
}
