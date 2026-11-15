/* See LICENSE file for copyright and license details. */
#include <wlr/backend/session.h>

#include "oranger.h"
#include "client.h"

void
quit(const Arg *argument)
{
	wl_display_terminate(display);
}

typedef struct {
	const char *name;
	int (*run)(Step *step);
} Builtin;

static int
wrongcount(Step *step, int count, const char *usage)
{
	if (step->count == count)
		return 0;
	step->message = usage;
	return 1;
}

static int
window_at(Step *step, const char *address, Client **client)
{
	Location location;
	int status = address_resolve(address, &location, &step->message);

	if (status != StepDone)
		return status;
	if (!location.client) {
		step->message = "no window there";
		return StepBadArgument;
	}
	*client = location.client;
	return StepDone;
}

/* "+N" and "-N" are relative, a bare number is absolute */
static int
signed_word(const char *word)
{
	return *word == '+' || *word == '-';
}

static void
workspace_show(Monitor *monitor, int workspace)
{
	uint32_t tags = 1u << (workspace - 1);

	if (monitor->tagset[monitor->selectedtags] == tags)
		return;
	monitor->selectedtags ^= 1;
	monitor->tagset[monitor->selectedtags] = tags;
	focusclient(focustop(monitor), 1);
	arrange(monitor);
}

static int
builtin_focus(Step *step)
{
	Location location;
	int status;

	if (wrongcount(step, 1, "usage: :focus <address>"))
		return StepBadArgument;
	if ((status = address_resolve(step->words[0], &location, &step->message)) != StepDone)
		return status;
	if (location.client && location.client->slot && !slot_shown(location.client->slot)) {
		step->message = "that slot is hidden; :show it";
		return StepBadArgument;
	}
	if (location.workspace)
		workspace_show(location.monitor, location.workspace);
	if (location.client)
		focusclient(location.client, 1);
	return StepDone;
}

/* Inserts the window at the destination's position; the rest move down one. */
static int
builtin_move(Step *step)
{
	Location destination;
	Client *client, *next;
	int status, count;

	if (wrongcount(step, 2, "usage: :move <address> <address>"))
		return StepBadArgument;
	if ((status = window_at(step, step->words[0], &client)) != StepDone
			|| (status = address_resolve(step->words[1], &destination, &step->message)) != StepDone)
		return status;
	if (client->slot || !destination.workspace) {
		step->message = "slots claim their windows by app id";
		return StepBadArgument;
	}

	wl_list_remove(&client->link);
	client->tags = 1u << (destination.workspace - 1);
	if ((next = layout_window(destination.monitor, destination.workspace, destination.position)))
		wl_list_insert(next->link.prev, &client->link);
	else if ((count = layout_count(destination.monitor, destination.workspace)))
		wl_list_insert(&layout_window(destination.monitor, destination.workspace, count)->link,
				&client->link);
	else
		wl_list_insert(&clients, &client->link);
	focusclient(focustop(selectedmonitor), 1);
	arrange(destination.monitor);
	return StepDone;
}

static int
builtin_close(Step *step)
{
	Client *client;
	int status;

	if (wrongcount(step, 1, "usage: :close <address>"))
		return StepBadArgument;
	if ((status = window_at(step, step->words[0], &client)) == StepDone)
		client_send_close(client);
	return status;
}

static int
builtin_float(Step *step)
{
	Client *client;
	int status;

	if (wrongcount(step, 1, "usage: :float <address>"))
		return StepBadArgument;
	if ((status = window_at(step, step->words[0], &client)) == StepDone && !client->isfullscreen)
		setfloating(client, !client->isfloating);
	return status;
}

static int
builtin_full(Step *step)
{
	Client *client;
	int status;

	if (wrongcount(step, 1, "usage: :full <address>"))
		return StepBadArgument;
	if ((status = window_at(step, step->words[0], &client)) == StepDone)
		setfullscreen(client, !client->isfullscreen);
	return status;
}

/* With no name it goes back to the last layout. */
static int
builtin_layout(Step *step)
{
	const Layout *layout;
	int index;

	if (step->count > 1) {
		step->message = "usage: :layout [<name>]";
		return StepBadArgument;
	}
	if (!step->count) {
		setlayout(NULL);
		return StepDone;
	}
	for (layout = layouts; layout < layouts + layoutcount; layout++)
		if (!strcmp(layout->name, step->words[0])) {
			setlayout(&(Arg){.pointer = layout});
			return StepDone;
		}
	for (index = 0; index < lualayoutcount; index++)
		if (!strcmp(lualayoutnames[index], step->words[0])) {
			setlayout(&(Arg){.pointer = &lualayouts[index]});
			return StepDone;
		}
	step->message = "no layout by that name";
	return StepBadArgument;
}

static int
builtin_mfact(Step *step)
{
	char *end;
	float factor;

	if (wrongcount(step, 1, "usage: :mfact <fraction>, +<fraction> or -<fraction>"))
		return StepBadArgument;
	if (!selectedmonitor) {
		step->message = "no monitor";
		return StepBadArgument;
	}
	factor = strtof(step->words[0], &end);
	if (end == step->words[0] || *end) {
		step->message = "not a number";
		return StepBadArgument;
	}
	if (signed_word(step->words[0]))
		factor += selectedmonitor->masterfactor;
	if (factor < 0.1f || factor > 0.9f) {
		step->message = "mfact stays between 0.1 and 0.9";
		return StepBadArgument;
	}
	selectedmonitor->masterfactor = factor;
	arrange(selectedmonitor);
	return StepDone;
}

static int
builtin_nmaster(Step *step)
{
	char *end;
	long count;

	if (wrongcount(step, 1, "usage: :nmaster <count>, +<count> or -<count>"))
		return StepBadArgument;
	if (!selectedmonitor) {
		step->message = "no monitor";
		return StepBadArgument;
	}
	count = strtol(step->words[0], &end, 10);
	if (end == step->words[0] || *end) {
		step->message = "not a number";
		return StepBadArgument;
	}
	if (signed_word(step->words[0]))
		count += selectedmonitor->mastercount;
	selectedmonitor->mastercount = MAX(count, 0);
	arrange(selectedmonitor);
	return StepDone;
}

/* Without an address it focuses the next monitor; with one, it sends that window there. */
static int
builtin_monitor(Step *step)
{
	enum wlr_direction direction;
	Client *client;
	int index = 0, status, monitorcount = wl_list_length(&monitors);

	if (step->count < 1 || step->count > 2
			|| (strcmp(step->words[0], "+1") && strcmp(step->words[0], "-1"))) {
		step->message = "usage: :monitor +1|-1 [<address>]";
		return StepBadArgument;
	}
	if (!selectedmonitor) {
		step->message = "no monitor";
		return StepBadArgument;
	}
	direction = *step->words[0] == '+' ? WLR_DIRECTION_RIGHT : WLR_DIRECTION_LEFT;
	if (step->count == 2) {
		if ((status = window_at(step, step->words[1], &client)) == StepDone)
			setmon(client, dirtomon(direction), 0);
		return status;
	}
	do /* skip disabled monitors */
		selectedmonitor = dirtomon(direction);
	while (!selectedmonitor->wlr_output->enabled && index++ < monitorcount);
	focusclient(focustop(selectedmonitor), 1);
	return StepDone;
}

static int
builtin_where(Step *step)
{
	Client *client;
	int status;

	if (wrongcount(step, 1, "usage: :where <address>"))
		return StepBadArgument;
	if ((status = window_at(step, step->words[0], &client)) == StepDone) {
		record_number(step->answer, "pid", client_get_pid(client));
		record_text(step->answer, "app", client_get_appid(client));
	}
	return status;
}

/* :toggle and :show; left and right go together */
static int
slot_argument(Step *step, const char *verb)
{
	static char usage[48];
	int slot;

	if (step->count == 1 && (slot = slot_named(step->words[0])))
		return slot;
	snprintf(usage, sizeof usage, "usage: :%s left|right|bottom", verb);
	step->message = usage;
	return SlotNone;
}

static int
builtin_toggle(Step *step)
{
	int slot = slot_argument(step, "toggle");

	if (!slot)
		return StepBadArgument;
	slot_toggle(slot, !slot_shown(slot));
	return StepDone;
}

static int
builtin_show(Step *step)
{
	int slot = slot_argument(step, "show");

	if (!slot)
		return StepBadArgument;
	slot_toggle(slot, 1);
	if (slot_window(slot))
		focusclient(slot_window(slot), 1);
	return StepDone;
}

static int
builtin_reload(Step *step)
{
	if (wrongcount(step, 0, "usage: :reload"))
		return StepBadArgument;
	reload(NULL);
	return StepDone;
}

static int
builtin_quit(Step *step)
{
	if (wrongcount(step, 0, "usage: :quit"))
		return StepBadArgument;
	quit(NULL);
	return StepDone;
}

static int
builtin_chvt(Step *step)
{
	long terminal;

	if (wrongcount(step, 1, "usage: :chvt <1 to 12>"))
		return StepBadArgument;
	if ((terminal = strtol(step->words[0], NULL, 10)) < 1 || terminal > 12) {
		step->message = "usage: :chvt <1 to 12>";
		return StepBadArgument;
	}
	if (!session) {
		step->message = "no session to switch, oranger is nested";
		return StepBadArgument;
	}
	wlr_session_change_vt(session, (unsigned int)terminal);
	return StepDone;
}

static const Builtin builtins[] = {
	{ "focus",   builtin_focus },
	{ "move",    builtin_move },
	{ "close",   builtin_close },
	{ "float",   builtin_float },
	{ "full",    builtin_full },
	{ "layout",  builtin_layout },
	{ "toggle",  builtin_toggle },
	{ "show",    builtin_show },
	{ "mfact",   builtin_mfact },
	{ "nmaster", builtin_nmaster },
	{ "monitor", builtin_monitor },
	{ "where",   builtin_where },
	{ "reload",  builtin_reload },
	{ "quit",    builtin_quit },
	{ "chvt",    builtin_chvt },
};

static const Builtin *
builtin_named(const char *name)
{
	const Builtin *builtin;
	for (builtin = builtins; builtin < END(builtins); builtin++)
		if (!strcmp(builtin->name, name))
			return builtin;
	return NULL;
}

int
step_builtin(const char *name)
{
	return builtin_named(name) != NULL;
}

/* Is the first word of this text a :verb that oranger runs itself? */
int
step_known(const char *text)
{
	char verb[32];
	size_t length = strcspn(text, " \t");

	if (*text != ':' || length < 2 || length >= sizeof verb)
		return 0;
	memcpy(verb, text + 1, length - 1);
	verb[length - 1] = '\0';
	return builtin_named(verb) || luabuiltin_find(verb) >= 0;
}

int
step_run(const char *text, Record *answer, const char **message)
{
	char buffer[KIPPLINE], *save, *verb, *word;
	static char unknown[64];
	Step step = {.answer = answer};
	const Builtin *builtin;
	int status;

	snprintf(buffer, sizeof buffer, "%s", text);
	verb = strtok_r(buffer, " \t", &save);
	if (!verb || *verb != ':' || !verb[1]) {
		*message = "a step is a :builtin and its words";
		return StepBadArgument;
	}
	verb++;
	while ((word = strtok_r(NULL, " \t", &save))) {
		if (step.count == STEPWORDS) {
			*message = "too many words";
			return StepBadArgument;
		}
		step.words[step.count++] = word;
	}

	if ((builtin = builtin_named(verb)))
		status = builtin->run(&step);
	else if ((status = luabuiltin_run(verb, &step)) < 0) {
		snprintf(unknown, sizeof unknown, "unknown builtin :%s", verb);
		*message = unknown;
		return StepBadCommand;
	}
	*message = step.message;
	if (status == StepDone)
		wire_publish(); /* the facts change before wm_done reaches a reader */
	return status;
}
