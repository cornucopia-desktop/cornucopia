/* See LICENSE file for copyright and license details. */
#include <sys/inotify.h>
#include <sys/stat.h>
#include "oranger.h"
#include "forms.h"
#include "items.h"

/* Each side's items and their settled places, as fractions of the tray, in
 * $XDG_STATE_HOME/oranger/tray-SIDE.conf, read at start and again when changed. The path items'
 * folders are watched too: an item whose file is renamed in its folder follows it, and one whose
 * file is deleted or moved away leaves. */

#define FOLDEREVENTS (IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR | IN_MASK_ADD)

typedef struct {
	int watch;
	char *folder; /* with its closing / */
} FolderWatch;

static const char *const sidenames[] = { "left", "right" };
static int watchdescriptor = -1, statewatch;
static FolderWatch *folderwatches;
static size_t foldercount;
static struct wl_event_source *watchsource;
/* renames' first halves, waiting for their second: inotify need not give the two in a row */
#define MOVEFROMLIMIT 16
static struct {
	int waiting;
	int watch;
	uint32_t cookie;
	char name[NAME_MAX + 1];
} movefroms[MOVEFROMLIMIT];
static size_t movefromnext; /* the slot the next first half takes: the oldest */

static int
fraction(const forms_value *value, double *number)
{
	return forms_decimal(value, number) && *number >= 0 && *number <= 1;
}

/* An item without a place starts at the top middle and is pushed from there. */
static void
readitems(int side)
{
	ItemList *list = &itemlists[side];
	char *text = piece_text_read(list->path, TEXTMAXIMUM);
	const forms_value *all, *form;
	forms_file *file;
	const char *uri;
	double x, y;
	uint32_t index;

	if (!text)
		text = strdup("");
	if (list->written && !strcmp(text, list->written)) {
		free(text);
		return;
	}
	file = forms_read_text(list->path, text);
	if (forms_problem(file))
		fprintf(stderr, "oranger: %s\n", forms_problem(file));
	forgethold(side);
	freeitems(list);
	all = forms_all(file);
	for (index = 0; index < all->length; index++) {
		form = &all->items[index];
		if (strcmp(forms_kind(form), "item") || !*(uri = forms_field_text(file, form, "uri")))
			continue;
		if (!fraction(forms_field(file, form, "x"), &x) || !fraction(forms_field(file, form, "y"), &y)) {
			x = 0.5;
			y = 0;
		}
		list->items = erealloc(list->items, (list->count + 1) * sizeof(*list->items));
		list->items[list->count++] = makeitem(uri, x, y);
	}
	forms_close(file);
	free(list->written);
	list->written = text;
	list->moved = 0;
	staletray(side);
	itemschanged();
}

/* " and \ are percent-encoded, as a URI allows */
void
writeitems(int side)
{
	ItemList *list = &itemlists[side];
	char *text = NULL;
	size_t length = 0, index;
	const char *at;
	FILE *stream = open_memstream(&text, &length);

	if (!stream)
		return;
	fputs("; oranger's tray items: it rewrites this file as they move\n", stream);
	for (index = 0; index < list->count; index++) {
		fputs("(item :uri \"", stream);
		for (at = list->items[index].uri; *at; at++) {
			if (*at == '"' || *at == '\\')
				fprintf(stream, "%%%02X", (unsigned char)*at);
			else
				fputc(*at, stream);
		}
		fprintf(stream, "\" :x %.4f :y %.4f)\n", list->items[index].x, list->items[index].y);
	}
	fclose(stream);

	if (!replacefile(list->path, text, length)) {
		fprintf(stderr, "oranger: cannot write %s\n", list->path);
		free(text);
		return;
	}
	free(list->written);
	list->written = text;
	list->moved = 0;
}

static FolderWatch *
findwatch(FolderWatch *watches, size_t count, int watch)
{
	size_t index;
	for (index = 0; index < count; index++) {
		if (watches[index].watch == watch)
			return &watches[index];
	}
	return NULL;
}

/* each path item's folder, the ones no item is in any more let go */
void
watchfolders(void)
{
	FolderWatch *former = folderwatches;
	size_t formercount = foldercount, index;
	int watch, side;
	char folder[PATH_MAX], *slash;
	Item *item;

	if (watchdescriptor < 0)
		return;
	folderwatches = NULL;
	foldercount = 0;
	for (side = TrayLeft; side <= TrayRight; side++) {
		for (item = itemlists[side].items; item < itemlists[side].items + itemlists[side].count; item++) {
			if (item->kind != ItemPath)
				continue;
			snprintf(folder, sizeof(folder), "%s", item->path);
			if (!(slash = strrchr(folder, '/')))
				continue;
			slash[1] = '\0';
			item->watch = watch = inotify_add_watch(watchdescriptor, folder, FOLDEREVENTS);
			if (watch < 0 || watch == statewatch || findwatch(folderwatches, foldercount, watch))
				continue;
			folderwatches = erealloc(folderwatches, (foldercount + 1) * sizeof(*folderwatches));
			folderwatches[foldercount++] = (FolderWatch){ .watch = watch, .folder = strdup(folder) };
		}
	}
	for (index = 0; index < formercount; index++) {
		if (!findwatch(folderwatches, foldercount, former[index].watch))
			inotify_rm_watch(watchdescriptor, former[index].watch);
		free(former[index].folder);
	}
	free(former);
}

static int
followrename(const struct inotify_event *event, const char *oldname)
{
	FolderWatch *folder = findwatch(folderwatches, foldercount, event->wd);
	char oldpath[PATH_MAX], newpath[PATH_MAX];

	if (!folder)
		return 0;
	snprintf(oldpath, sizeof(oldpath), "%s%s", folder->folder, oldname);
	snprintf(newpath, sizeof(newpath), "%s%s", folder->folder, event->name);
	return renameitems(oldpath, newpath);
}

/* the path items in the event's folder, or all of them when events were lost */
static void
suspectitems(const struct inotify_event *event)
{
	Item *item;
	int side;

	for (side = TrayLeft; side <= TrayRight; side++) {
		for (item = itemlists[side].items; item < itemlists[side].items + itemlists[side].count; item++)
			item->suspect |= event->mask & IN_Q_OVERFLOW || item->watch == event->wd;
	}
}

/* suspect path items whose path names nothing now leave; returns whether any did */
static int
removegone(void)
{
	struct stat status;
	Item *item;
	size_t index;
	int side, removed = 0;

	for (side = TrayLeft; side <= TrayRight; side++) {
		for (index = itemlists[side].count; index-- > 0;) {
			item = &itemlists[side].items[index];
			if (item->kind == ItemPath && item->suspect && lstat(item->path, &status)
					&& (errno == ENOENT || errno == ENOTDIR)) {
				takeout(side, index);
				removed = 1;
			} else {
				item->suspect = 0;
			}
		}
	}
	return removed;
}

/* a rename in one folder followed; returns whether items changed */
static int
folderevent(const struct inotify_event *event)
{
	size_t index;

	if (event->mask & IN_MOVED_FROM) {
		index = movefromnext;
		movefromnext = (movefromnext + 1) % MOVEFROMLIMIT;
		movefroms[index].waiting = 1;
		movefroms[index].watch = event->wd;
		movefroms[index].cookie = event->cookie;
		snprintf(movefroms[index].name, sizeof(movefroms[index].name), "%s", event->name);
	} else if (event->mask & IN_MOVED_TO) {
		for (index = 0; index < MOVEFROMLIMIT; index++) {
			if (movefroms[index].waiting && movefroms[index].cookie == event->cookie
					&& movefroms[index].watch == event->wd) {
				movefroms[index].waiting = 0;
				return followrename(event, movefroms[index].name);
			}
		}
	}
	return 0;
}

static int
changed(int descriptor, uint32_t mask, void *data)
{
	char events[4096] __attribute__((aligned(__alignof__(struct inotify_event))));
	const struct inotify_event *event;
	char name[32];
	ssize_t length;
	char *at;
	int side, itemsmoved = 0;

	while ((length = read(descriptor, events, sizeof(events))) > 0) {
		for (at = events; at < events + length; at += sizeof(*event) + event->len) {
			event = (const struct inotify_event *)at;
			if (event->wd != statewatch) {
				itemsmoved |= folderevent(event);
				if (!(event->mask & IN_IGNORED))
					suspectitems(event);
				continue;
			}
			for (side = TrayLeft; side <= TrayRight; side++) {
				snprintf(name, sizeof(name), "tray-%s.conf", sidenames[side]);
				if (event->len && !strcmp(event->name, name))
					readitems(side);
			}
		}
	}
	if (removegone() || itemsmoved)
		itemschanged();
	return 0;
}

/* ~/.local/state/oranger, made when missing, and watched */
void
openitems(void)
{
	char folder[PATH_MAX];
	int side;

	if (!forms_path("~/.local/state/oranger", folder, sizeof(folder))) {
		fprintf(stderr, "oranger: the tray files' path does not fit, so there are no tray items\n");
		return;
	}
	for (side = TrayLeft; side <= TrayRight; side++)
		snprintf(itemlists[side].path, sizeof(itemlists[side].path), "%s/tray-%s.conf", folder, sidenames[side]);
	piece_parents_make(itemlists[TrayLeft].path, 0755);

	watchdescriptor = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
	if (watchdescriptor >= 0 && (statewatch = inotify_add_watch(watchdescriptor, folder, IN_CLOSE_WRITE | IN_MOVED_TO)) >= 0)
		watchsource = wl_event_loop_add_fd(event_loop, watchdescriptor, WL_EVENT_READABLE, changed, NULL);
	else
		fprintf(stderr, "oranger: cannot watch %s, so its tray files are read only at start\n", folder);
	for (side = TrayLeft; side <= TrayRight; side++)
		readitems(side);
}

void
closeitems(void)
{
	size_t index;
	int side;
	if (watchsource)
		wl_event_source_remove(watchsource);
	if (watchdescriptor >= 0)
		close(watchdescriptor);
	stoppush();
	for (side = TrayLeft; side <= TrayRight; side++) {
		freeitems(&itemlists[side]);
		free(itemlists[side].written);
	}
	for (index = 0; index < foldercount; index++)
		free(folderwatches[index].folder);
	free(folderwatches);
	folderwatches = NULL;
	foldercount = 0;
}
