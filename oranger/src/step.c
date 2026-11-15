/* See LICENSE file for copyright and license details. */
#include <unistd.h>
#include <wlr/backend/session.h>

#include "oranger.h"
#include "client.h"

static void chvt(const Arg *argument);
static void focusmon(const Arg *argument);
static void spawn(const Arg *argument);
static void tag(const Arg *argument);
static void tagmon(const Arg *argument);
static void toggletag(const Arg *argument);
static void toggleview(const Arg *argument);
static void view(const Arg *argument);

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
chvt(const Arg *argument)
{
	wlr_session_change_vt(session, argument->unsignedinteger);
}

static void
focusmon(const Arg *argument)
{
	int index = 0, monitorcount = wl_list_length(&monitors);
	if (monitorcount) {
		do /* don't switch to disabled monitors */
			selectedmonitor = dirtomon(argument->integer);
		while (!selectedmonitor->wlr_output->enabled && index++ < monitorcount);
	}
	focusclient(focustop(selectedmonitor), 1);
}

void
quit(const Arg *argument)
{
	wl_display_terminate(display);
}

static void
spawn(const Arg *argument)
{
	if (fork() == 0) {
		dup2(STDERR_FILENO, STDOUT_FILENO);
		setsid();
		execvp(((char **)argument->pointer)[0], (char **)argument->pointer);
		die("oranger: execvp %s failed:", ((char **)argument->pointer)[0]);
	}
}

static void
tag(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (!selected || (argument->unsignedinteger & TAGMASK) == 0)
		return;

	selected->tags = argument->unsignedinteger & TAGMASK;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	wire_publish();
}

static void
tagmon(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (selected)
		setmon(selected, dirtomon(argument->integer), 0);
}

static void
toggletag(const Arg *argument)
{
	uint32_t newtags;
	Client *selected = focustop(selectedmonitor);
	if (!selected || !(newtags = selected->tags ^ (argument->unsignedinteger & TAGMASK)))
		return;

	selected->tags = newtags;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	wire_publish();
}

static void
toggleview(const Arg *argument)
{
	uint32_t newtagset;
	if (!(newtagset = selectedmonitor ? selectedmonitor->tagset[selectedmonitor->selectedtags] ^ (argument->unsignedinteger & TAGMASK) : 0))
		return;

	selectedmonitor->tagset[selectedmonitor->selectedtags] = newtagset;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	wire_publish();
}

static void
view(const Arg *argument)
{
	if (!selectedmonitor || (argument->unsignedinteger & TAGMASK) == selectedmonitor->tagset[selectedmonitor->selectedtags])
		return;
	selectedmonitor->selectedtags ^= 1; /* toggle selected tagset */
	if (argument->unsignedinteger & TAGMASK)
		selectedmonitor->tagset[selectedmonitor->selectedtags] = argument->unsignedinteger & TAGMASK;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	wire_publish();
}

const Action *
actionbyname(const char *name)
{
	const Action *action;
	for (action = actions; action < END(actions); action++)
		if (!strcmp(action->name, name))
			return action;
	return NULL;
}

/* (hole step-table :tags (oranger) :sev gap) every WM_LINE answers badcmd until the builtins exist */
int
step_run(const char *step, Record *answer, const char **message)
{
	*message = "builtins are not built yet";
	return StepBadCommand;
}
