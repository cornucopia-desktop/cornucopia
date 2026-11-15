/* @ workspaces and # windows. See Steps in docs/wire.md */
#include "oranger.h"

static int
wrap(int value, int count)
{
	return ((value - 1) % count + count) % count + 1;
}

/* Reads "", "+N", "-N" or "N" up to the next '#' or the end. "" counts as +0. */
static int
address_number(const char **scan, int *value, int *relative)
{
	char *end;

	*relative = 1;
	*value = 0;
	if (!**scan || **scan == '#')
		return 1;
	*relative = **scan == '+' || **scan == '-';
	*value = (int)strtol(*scan, &end, 10);
	if (end == *scan || end[-1] == '+' || end[-1] == '-')
		return 0;
	*scan = end;
	return 1;
}

int
address_resolve(const char *text, Location *location, const char **message)
{
	Monitor *monitor = selectedmonitor;
	Client *focused;
	const char *scan = text;
	int workspace, position, value, relative, count;

	*message = "bad address";
	if (!monitor) {
		*message = "no monitor";
		return StepBadArgument;
	}
	focused = focustop(monitor);
	workspace = workspace_number(monitor->tagset[monitor->selectedtags]);
	position = focused ? layout_position(focused) : 1;

	if (*scan != '@' && *scan != '#')
		return StepBadArgument;
	if (*scan == '@') {
		scan++;
		if (!strcmp(scan, "left") || !strcmp(scan, "right") || !strcmp(scan, "bottom")) {
			/* (hole slots :tags (oranger) :sev gap) @left, @right and @bottom answer badarg */
			*message = "slots are not built yet";
			return StepBadArgument;
		}
		if (!address_number(&scan, &value, &relative))
			return StepBadArgument;
		workspace = relative ? wrap(workspace + value, TAGCOUNT) : value;
		if (workspace < 1 || workspace > TAGCOUNT) {
			*message = "workspaces are @1 to @9";
			return StepBadArgument;
		}
	}
	count = layout_count(monitor, workspace);
	if (*scan == '#') {
		scan++;
		if (*scan == '*') {
			/* (hole every-window :tags (oranger) :sev gap) #* answers badarg */
			*message = "#* is not built yet";
			return StepBadArgument;
		}
		if (!address_number(&scan, &value, &relative) || (!relative && value < 1))
			return StepBadArgument;
		position = !relative ? value : count ? wrap(position + value, count) : 1;
	}
	if (*scan)
		return StepBadArgument;

	location->monitor = monitor;
	location->workspace = workspace;
	location->position = position;
	location->client = count ? layout_window(monitor, workspace, MIN(position, count)) : NULL;
	return StepDone;
}
