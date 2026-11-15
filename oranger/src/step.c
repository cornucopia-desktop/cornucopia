/* See LICENSE file for copyright and license details. */
#include <unistd.h>
#include <wlr/backend/session.h>

#include "oranger.h"
#include "client.h"

static void chvt(const Arg *arg);
static void focusmon(const Arg *arg);
static void spawn(const Arg *arg);
static void tag(const Arg *arg);
static void tagmon(const Arg *arg);
static void toggletag(const Arg *arg);
static void toggleview(const Arg *arg);
static void view(const Arg *arg);

/* by name, so keys[], Lua binds and dispatchers reach the same functions */
const Action actions[] = {
	{ "reload",           reload,           ARG_NONE   },
	{ "chvt",             chvt,             ARG_UI     },
	{ "focusmon",         focusmon,         ARG_I      },
	{ "focusstack",       focusstack,       ARG_I      },
	{ "incnmaster",       incnmaster,       ARG_I      },
	{ "killclient",       killclient,       ARG_NONE   },
	{ "moveresize",       moveresize,       ARG_UI     },
	{ "quit",             quit,             ARG_NONE   },
	{ "setlayout",        setlayout,        ARG_LAYOUT },
	{ "setmfact",         setmfact,         ARG_F      },
	{ "spawn",            spawn,            ARG_CMD    },
	{ "tag",              tag,              ARG_TAG     },
	{ "tagmon",           tagmon,           ARG_I      },
	{ "togglefloating",   togglefloating,   ARG_NONE   },
	{ "togglefullscreen", togglefullscreen, ARG_NONE   },
	{ "toggletag",        toggletag,        ARG_TAG     },
	{ "toggleview",       toggleview,       ARG_TAG     },
	{ "view",             view,             ARG_TAG     },
	{ "zoom",             zoom,             ARG_NONE   },
};
const size_t actioncount = LENGTH(actions);

static void
chvt(const Arg *arg)
{
	wlr_session_change_vt(session, arg->ui);
}

static void
focusmon(const Arg *arg)
{
	int i = 0, nmons = wl_list_length(&mons);
	if (nmons) {
		do /* don't switch to disabled mons */
			selmon = dirtomon(arg->i);
		while (!selmon->wlr_output->enabled && i++ < nmons);
	}
	focusclient(focustop(selmon), 1);
}

void
quit(const Arg *arg)
{
	wl_display_terminate(dpy);
}

static void
spawn(const Arg *arg)
{
	if (fork() == 0) {
		dup2(STDERR_FILENO, STDOUT_FILENO);
		setsid();
		execvp(((char **)arg->v)[0], (char **)arg->v);
		die("oranger: execvp %s failed:", ((char **)arg->v)[0]);
	}
}

static void
tag(const Arg *arg)
{
	Client *sel = focustop(selmon);
	if (!sel || (arg->ui & TAGMASK) == 0)
		return;

	sel->tags = arg->ui & TAGMASK;
	focusclient(focustop(selmon), 1);
	arrange(selmon);
	printstatus();
}

static void
tagmon(const Arg *arg)
{
	Client *sel = focustop(selmon);
	if (sel)
		setmon(sel, dirtomon(arg->i), 0);
}

static void
toggletag(const Arg *arg)
{
	uint32_t newtags;
	Client *sel = focustop(selmon);
	if (!sel || !(newtags = sel->tags ^ (arg->ui & TAGMASK)))
		return;

	sel->tags = newtags;
	focusclient(focustop(selmon), 1);
	arrange(selmon);
	printstatus();
}

static void
toggleview(const Arg *arg)
{
	uint32_t newtagset;
	if (!(newtagset = selmon ? selmon->tagset[selmon->seltags] ^ (arg->ui & TAGMASK) : 0))
		return;

	selmon->tagset[selmon->seltags] = newtagset;
	focusclient(focustop(selmon), 1);
	arrange(selmon);
	printstatus();
}

static void
view(const Arg *arg)
{
	if (!selmon || (arg->ui & TAGMASK) == selmon->tagset[selmon->seltags])
		return;
	selmon->seltags ^= 1; /* toggle sel tagset */
	if (arg->ui & TAGMASK)
		selmon->tagset[selmon->seltags] = arg->ui & TAGMASK;
	focusclient(focustop(selmon), 1);
	arrange(selmon);
	printstatus();
}

const Action *
actionbyname(const char *name)
{
	const Action *a;
	for (a = actions; a < END(actions); a++)
		if (!strcmp(a->name, name))
			return a;
	return NULL;
}
