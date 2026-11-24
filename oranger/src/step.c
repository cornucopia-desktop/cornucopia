/* See LICENSE file for copyright and license details. */
#include "oranger.h"

void
chvt(const Arg *argument)
{
	wlr_session_change_vt(session, argument->unsignedinteger);
}

void
focusmon(const Arg *argument)
{
	int index = 0, monitorcount = wl_list_length(&monitors);
	if (monitorcount) {
		do /* don't switch to disabled mons */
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

void
spawn(const Arg *argument)
{
	if (fork() == 0) {
		dup2(STDERR_FILENO, STDOUT_FILENO);
		setsid();
		execvp(((char **)argument->pointer)[0], (char **)argument->pointer);
		die("oranger: execvp %s failed:", ((char **)argument->pointer)[0]);
	}
}

void
tag(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (!selected || (argument->unsignedinteger & TAGMASK) == 0)
		return;

	selected->tags = argument->unsignedinteger & TAGMASK;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	printstatus();
}

void
tagmon(const Arg *argument)
{
	Client *selected = focustop(selectedmonitor);
	if (selected)
		setmon(selected, dirtomon(argument->integer), 0);
}

void
toggletag(const Arg *argument)
{
	uint32_t newtags;
	Client *selected = focustop(selectedmonitor);
	if (!selected || !(newtags = selected->tags ^ (argument->unsignedinteger & TAGMASK)))
		return;

	selected->tags = newtags;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	printstatus();
}

void
toggleview(const Arg *argument)
{
	uint32_t newtagset;
	if (!(newtagset = selectedmonitor ? selectedmonitor->tagset[selectedmonitor->selectedtags] ^ (argument->unsignedinteger & TAGMASK) : 0))
		return;

	selectedmonitor->tagset[selectedmonitor->selectedtags] = newtagset;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	printstatus();
}

/* (hole oranger-shared-tags :tags oranger) tags are per monitor; tags 1 to 9 should be shared, each shown on one monitor, and mod+N should focus the monitor showing N (decision 1). */
void
view(const Arg *argument)
{
	if (!selectedmonitor || (argument->unsignedinteger & TAGMASK) == selectedmonitor->tagset[selectedmonitor->selectedtags])
		return;
	selectedmonitor->selectedtags ^= 1; /* toggle sel tagset */
	if (argument->unsignedinteger & TAGMASK)
		selectedmonitor->tagset[selectedmonitor->selectedtags] = argument->unsignedinteger & TAGMASK;
	focusclient(focustop(selectedmonitor), 1);
	arrange(selectedmonitor);
	printstatus();
}
