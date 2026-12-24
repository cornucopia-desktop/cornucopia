/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>

#include "kipp.h"
#include "oranger.h"

#define FACTLIMIT 256
#define LOCKPATIENCE 5 /* seconds; a monitor on another text console draws nothing */

typedef struct {
	char topic[KIPP_MAX_LINE];
	char line[KIPP_MAX_LINE];
	int seen;
} Fact;

typedef struct {
	struct wl_list link;
	int descriptor;
	struct wl_event_source *source;
	char input[KIPP_MAX_LINE];
	int length;
} Reader;

static void broadcast(const char *line);
static void dropreader(Reader *reader);
static void factset(const char *topic, struct kipp_record *record);
static int fitting(const char *text, int room);
static Monitor *namedmonitor(const char *name);
static void obey(const struct kipp_message *message);
static int readerarrive(int descriptor, uint32_t mask, void *data);
static int readerspeak(int descriptor, uint32_t mask, void *data);
static int sendline(Reader *reader, const char *line);

static Fact facts[FACTLIMIT];
static int factcount;
static struct wl_list readers = {&readers, &readers};
static int listendescriptor = -1;
static struct wl_event_source *listensource;
static struct sockaddr_un address = {.sun_family = AF_UNIX};

void
broadcast(const char *line)
{
	Reader *reader, *next;
	wl_list_for_each_safe(reader, next, &readers, link) {
		if (!sendline(reader, line))
			dropreader(reader);
	}
}

void
dropreader(Reader *reader)
{
	wl_event_source_remove(reader->source);
	close(reader->descriptor);
	wl_list_remove(&reader->link);
	free(reader);
}

/* A changed or new fact goes out; an unchanged one is silence. */
void
factset(const char *topic, struct kipp_record *record)
{
	static int toldfull;
	const char *line = kipp_text(record);
	int index;

	if (!line)
		return;
	for (index = 0; index < factcount; index++) {
		if (strcmp(facts[index].topic, topic) != 0)
			continue;
		facts[index].seen = 1;
		if (strcmp(facts[index].line, line) != 0) {
			strcpy(facts[index].line, line);
			broadcast(line);
		}
		return;
	}
	if (factcount == FACTLIMIT) {
		if (!toldfull)
			fprintf(stderr, "oranger: past %d facts, so the ones after are not published\n", FACTLIMIT);
		toldfull = 1;
		return;
	}
	snprintf(facts[factcount].topic, sizeof(facts[factcount].topic), "%s", topic);
	strcpy(facts[factcount].line, line);
	facts[factcount].seen = 1;
	factcount++;
	broadcast(line);
}

/* The longest start of text within room bytes, cut between UTF-8 characters. */
int
fitting(const char *text, int room)
{
	int length = (int)strlen(text);

	if (length <= room)
		return length;
	length = room;
	while (length > 0 && ((unsigned char)text[length] & 0xC0) == 0x80)
		length--;
	return length;
}

Monitor *
namedmonitor(const char *name)
{
	Monitor *monitor;
	wl_list_for_each(monitor, &monitors, link) {
		if (!strcmp(monitor->wlr_output->name, name))
			return monitor;
	}
	return NULL;
}

void
obey(const struct kipp_message *message)
{
	const char *value, *action;
	const Choice *choice;
	Monitor *monitor;
	int tag;

	if (strcmp(message->verb, "publish") != 0)
		return;
	if (!strcmp(message->topic, "oranger/tag") && (value = kipp_value(message, "tag"))) {
		tag = atoi(value);
		if (tag >= 1 && tag <= TAGCOUNT)
			view(&(Arg){.unsignedinteger = 1u << (tag - 1)});
	} else if (!strcmp(message->topic, "oranger/tab") && (value = kipp_value(message, "tab"))) {
		if (!strcmp(value, "+1"))
			focustab(&(Arg){.integer = +1});
		else if (!strcmp(value, "-1"))
			focustab(&(Arg){.integer = -1});
		else
			showtab(&(Arg){.integer = atoi(value)});
	} else if (!strcmp(message->topic, "oranger/close")) {
		killclient(NULL);
	} else if (!strcmp(message->topic, "oranger/move") && (value = kipp_value(message, "tab"))) {
		movetab(&(Arg){.integer = atoi(value)});
	} else if (!strcmp(message->topic, "oranger/tray") && (value = kipp_value(message, "side"))
			&& (choice = findchoice(traysides, value))) {
		toggletray(&(Arg){.unsignedinteger = choice->value});
	} else if (!strcmp(message->topic, "oranger/nightlight") && (value = kipp_value(message, "action"))
			&& (choice = findchoice(switches, value))) {
		setnightlight(&(Arg){.unsignedinteger = choice->value});
	} else if (!strcmp(message->topic, "oranger/stayawake") && (value = kipp_value(message, "action"))
			&& (choice = findchoice(switches, value))) {
		setstayawake(&(Arg){.unsignedinteger = choice->value});
	} else if (!strcmp(message->topic, "oranger/dim") && (value = kipp_value(message, "monitor"))
			&& (monitor = namedmonitor(value)) && (action = kipp_value(message, "action"))) {
		if (!strcmp(action, "set") && (value = kipp_value(message, "percent")))
			setdim(monitor, atoi(value));
		else if (!strcmp(action, "step") && (value = kipp_value(message, "by")))
			stepdim(monitor, atoi(value));
	} else if (!strcmp(message->topic, "oranger/lock")) {
		lockscreen(NULL);
	} else if (!strcmp(message->topic, "oranger/quit")) {
		quit(NULL);
	}
}

/* A new reader gets the greeting and every current fact, then the changes. */
int
readerarrive(int descriptor, uint32_t mask, void *data)
{
	Reader *reader;
	int index;
	int accepted = accept(descriptor, NULL, NULL);

	if (accepted < 0)
		return 0;
	if (fd_set_nonblock(accepted) < 0 || fcntl(accepted, F_SETFD, FD_CLOEXEC) < 0) {
		close(accepted);
		return 0;
	}
	reader = ecalloc(1, sizeof(*reader));
	reader->descriptor = accepted;
	reader->source = wl_event_loop_add_fd(event_loop, accepted, WL_EVENT_READABLE, readerspeak, reader);
	wl_list_insert(&readers, &reader->link);
	if (!sendline(reader, "version\t2\tbroker=oranger")) {
		dropreader(reader);
		return 0;
	}
	for (index = 0; index < factcount; index++) {
		if (!sendline(reader, facts[index].line)) {
			dropreader(reader);
			return 0;
		}
	}
	return 0;
}

/* Requests, one line each. A request can change facts, and a broadcast can drop
 * this very reader, so the lines are copied out before any is obeyed. */
int
readerspeak(int descriptor, uint32_t mask, void *data)
{
	Reader *reader = data;
	struct kipp_message message;
	char lines[KIPP_MAX_LINE + 1];
	char *line, *end, *rest;
	ssize_t count;
	int used;

	if (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) {
		dropreader(reader);
		return 0;
	}
	count = recv(descriptor, reader->input + reader->length, sizeof(reader->input) - (size_t)reader->length, 0);
	if (count <= 0) {
		dropreader(reader);
		return 0;
	}
	reader->length += (int)count;
	for (end = reader->input + reader->length - 1; end >= reader->input && *end != '\n'; end--)
		;
	if (end < reader->input) {
		if (reader->length == (int)sizeof(reader->input))
			dropreader(reader);   /* a line over the limit */
		return 0;
	}
	used = (int)(end - reader->input) + 1;
	memcpy(lines, reader->input, (size_t)used);
	lines[used] = '\0';
	memmove(reader->input, reader->input + used, (size_t)(reader->length - used));
	reader->length -= used;

	for (line = strtok_r(lines, "\n", &rest); line; line = strtok_r(NULL, "\n", &rest)) {
		if (kipp_parse(&message, line) == 0)
			obey(&message);
	}
	return 0;
}

/* Whole or not at all: a reader whose buffer is full is dropped, never sent half a line. */
int
sendline(Reader *reader, const char *line)
{
	char text[KIPP_MAX_LINE + 1];
	int length = snprintf(text, sizeof(text), "%s\n", line);

	if (length < 0 || length >= (int)sizeof(text))
		return 0;
	return send(reader->descriptor, text, (size_t)length, MSG_NOSIGNAL | MSG_DONTWAIT) == length;
}

void
report(void)
{
	Monitor *monitor;
	Client *client;
	struct kipp_record record;
	char topic[KIPP_MAX_LINE], state[64];
	const char *name, *title;
	uint32_t occupiedtags, urgenttags, shown;
	int index, tag, room, position;

	for (index = 0; index < factcount; index++)
		facts[index].seen = 0;

	wl_list_for_each(monitor, &monitors, link) {
		name = monitor->wlr_output->name;
		occupiedtags = urgenttags = 0;
		position = 0;
		wl_list_for_each(client, &clients, link) {
			if (client->monitor != monitor)
				continue;
			occupiedtags |= client->tag;
			if (client->isurgent)
				urgenttags |= client->tag;

			snprintf(topic, sizeof(topic), "client/%u", client->number);
			kipp_begin(&record, "retain", topic);
			kipp_add(&record, "monitor", "%s", name);
			kipp_add(&record, "tag", "%d", __builtin_ctz(client->tag) + 1);
			kipp_add(&record, "position", "%d", position++);
			kipp_add(&record, "app", "%s", client_get_appid(client));
			factset(topic, &record);
		}
		shown = visibletags(monitor);

		if ((client = focustop(monitor))) {
			snprintf(topic, sizeof(topic), "title/%s", name);
			kipp_begin(&record, "retain", topic);
			title = client_get_title(client);
			room = (int)sizeof(record.buffer) - 1 - record.length - (int)strlen("\ttext=");
			kipp_add(&record, "text", "%.*s", fitting(title, room), title);
			factset(topic, &record);

			snprintf(topic, sizeof(topic), "app/%s", name);
			kipp_begin(&record, "retain", topic);
			kipp_add(&record, "id", "%s", client_get_appid(client));
			factset(topic, &record);
		}

		for (tag = 1; tag <= TAGCOUNT; tag++) {
			snprintf(state, sizeof(state), "%s%s%s",
				shown & 1u << (tag - 1) ? ",focused" : "",
				occupiedtags & 1u << (tag - 1) ? ",occupied" : "",
				urgenttags & 1u << (tag - 1) ? ",urgent" : "");
			if (!state[0])
				continue;
			snprintf(topic, sizeof(topic), "tag/%s/%d", name, tag);
			kipp_begin(&record, "retain", topic);
			kipp_add(&record, "state", "%s", state + 1);
			factset(topic, &record);
		}

		snprintf(topic, sizeof(topic), "dim/%s", name);
		kipp_begin(&record, "retain", topic);
		kipp_add(&record, "percent", "%d", monitor->dim);
		factset(topic, &record);

		if (monitor == selectedmonitor) {
			kipp_begin(&record, "retain", "focus");
			kipp_add(&record, "mon", "%s", name);
			factset("focus", &record);
		}
	}

	kipp_begin(&record, "retain", "nightlight");
	kipp_add(&record, "state", "%s", nightlight ? "on" : "off");
	factset("nightlight", &record);

	kipp_begin(&record, "retain", "stayawake");
	kipp_add(&record, "state", "%s", stayawake ? "on" : "off");
	factset("stayawake", &record);

	kipp_begin(&record, "retain", "lock");
	kipp_add(&record, "state", "%s", lockshown ? "on" : "off");
	factset("lock", &record);

	/* what was not seen this time is gone */
	for (index = factcount - 1; index >= 0; index--) {
		if (facts[index].seen)
			continue;
		kipp_begin(&record, "delete", facts[index].topic);
		if (kipp_text(&record))
			broadcast(kipp_text(&record));
		facts[index] = facts[--factcount];
	}
}

/* a click on a tray item, as an event: publish tray/open uri=URI side=left */
void
reporttrayopen(const char *uri, int side)
{
	struct kipp_record record;
	kipp_begin(&record, "publish", "tray/open");
	kipp_add(&record, "uri", "%s", uri);
	kipp_add(&record, "side", "%s", side == TrayLeft ? "left" : "right");
	reportevent(&record);
}

/* An event to every reader; kippsrv hands a request among them to the source that takes it. */
void
reportevent(struct kipp_record *record)
{
	if (kipp_text(record))
		broadcast(kipp_text(record));
}

static void
findsocket(void)
{
	snprintf(address.sun_path, sizeof(address.sun_path), "%s/oranger.sock", getenv("XDG_RUNTIME_DIR"));
}

static int
sayslocked(const struct kipp_message *message)
{
	const char *state = kipp_value(message, "state");
	return !strcmp(message->verb, "retain") && !strcmp(message->topic, "lock") && state && !strcmp(state, "on");
}

/* `oranger --lock`: asks the running oranger to lock, and returns once no monitor shows the session,
 * so what waits for it, like swayidle before a sleep, is safe to go on. */
int
requestlock(void)
{
	struct kipp_client *client;
	struct kipp_message message;
	struct kipp_record record;
	struct pollfd broker = {.events = POLLIN};
	time_t deadline = time(NULL) + LOCKPATIENCE;
	int received, shown = 0;

	if (!getenv("XDG_RUNTIME_DIR"))
		die("XDG_RUNTIME_DIR must be set");
	findsocket();
	if (!(client = kipp_open(address.sun_path, "lock"))) {
		fprintf(stderr, "oranger: cannot reach %s: %s\n", address.sun_path, strerror(errno));
		return EXIT_FAILURE;
	}
	broker.fd = kipp_descriptor(client);
	kipp_begin(&record, "publish", "oranger/lock");
	received = kipp_send(client, kipp_text(&record));
	while (!shown && received >= 0 && time(NULL) < deadline) {
		if ((received = kipp_receive(client, &message)) > 0)
			shown = sayslocked(&message);
		else if (received == 0)
			poll(&broker, 1, 1000);
	}
	kipp_close(client);
	if (!shown)
		fprintf(stderr, "oranger: the lock did not show on every monitor\n");
	return shown ? EXIT_SUCCESS : EXIT_FAILURE;
}

/* Another oranger already serving the path keeps it; this one serves nothing. */
void
reportopen(void)
{
	int probe;

	findsocket();
	probe = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (connect(probe, (struct sockaddr *)&address, sizeof(address)) == 0) {
		close(probe);
		fprintf(stderr, "oranger: %s is served by another oranger; not serving it\n", address.sun_path);
		return;
	}
	close(probe);
	unlink(address.sun_path);

	listendescriptor = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (bind(listendescriptor, (struct sockaddr *)&address, sizeof(address)) < 0
			|| listen(listendescriptor, 8) < 0) {
		fprintf(stderr, "oranger: cannot serve %s: %s\n", address.sun_path, strerror(errno));
		close(listendescriptor);
		listendescriptor = -1;
		return;
	}
	listensource = wl_event_loop_add_fd(event_loop, listendescriptor, WL_EVENT_READABLE, readerarrive, NULL);
}

void
reportclose(void)
{
	Reader *reader, *next;

	wl_list_for_each_safe(reader, next, &readers, link)
		dropreader(reader);
	if (listendescriptor < 0)
		return;
	wl_event_source_remove(listensource);
	close(listendescriptor);
	unlink(address.sun_path);
}
