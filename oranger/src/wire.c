/* oranger's kipp socket: the fact table, the stream to readers, WM_LINE in. See docs/wire.md */
#define _GNU_SOURCE /* accept4, strsep */
#include <errno.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include "oranger.h"
#include "client.h"

#define BACKLOGLIMIT (1 << 20) /* a reader this far behind is cut off */
#define REFERENCELIMIT 32

typedef struct {
	char *line; /* newline included */
	size_t length, keylength;
	unsigned int generation;
} Fact;

typedef struct {
	struct wl_list link;
	int descriptor, failed;
	struct wl_event_source *source;
	char input[KIPPLINE];
	size_t inputlength;
	int overlong; /* skipping the rest of a line past KIPPLINE */
	char *backlog;
	size_t backloglength;
} Connection;

static struct wl_list connections = {&connections, &connections};
static struct sockaddr_un address = {.sun_family = AF_UNIX};
static int listener = -1;
static struct wl_event_source *listensource;
static char displayname[64];

static Fact *facts;
static size_t factcount, factcapacity;
static unsigned int generation;

static void
record_append(Record *record, const char *text, size_t length, int clean)
{
	size_t index;

	for (index = 0; index < length; index++) {
		unsigned char character = text[index];
		if (record->length == KIPPLINE - 1) {
			record->truncated = 1;
			return;
		}
		record->text[record->length++] = clean && (character < ' ' || character == 0x7f)
				? ' ' : character;
	}
}

void
record_begin(Record *record, const char *kind)
{
	record->length = record->truncated = 0;
	record_append(record, kind, strlen(kind), 0);
	record->keylength = record->length;
}

void
record_subject(Record *record, const char *subject)
{
	record_append(record, "\t", 1, 0);
	record_append(record, subject, strlen(subject), 1);
	record->keylength = record->length;
}

void
record_text(Record *record, const char *key, const char *value)
{
	record_append(record, "\t", 1, 0);
	record_append(record, key, strlen(key), 0);
	record_append(record, "=", 1, 0);
	record_append(record, value ? value : "", value ? strlen(value) : 0, 1);
}

void
record_number(Record *record, const char *key, long value)
{
	char text[24];
	snprintf(text, sizeof text, "%ld", value);
	record_text(record, key, text);
}

/* A cut line must not end inside a UTF-8 sequence. */
static void
record_end(Record *record)
{
	size_t lead = record->length;

	if (record->truncated) {
		while (lead > 0 && (record->text[lead - 1] & 0xc0) == 0x80)
			lead--;
		if (lead > 0 && (record->text[lead - 1] & 0xc0) == 0xc0) {
			unsigned char first = record->text[lead - 1];
			size_t width = first >= 0xf0 ? 4 : first >= 0xe0 ? 3 : 2;
			if (record->length - (lead - 1) < width)
				record->length = lead - 1;
		}
	}
	record->text[record->length++] = '\n';
}

/* Marks the connection; its own handler closes it, so no caller holds a freed one. */
static void
connection_fail(Connection *connection)
{
	connection->failed = 1;
	free(connection->backlog);
	connection->backlog = NULL;
	connection->backloglength = 0;
	shutdown(connection->descriptor, SHUT_RDWR);
}

static void
connection_close(Connection *connection)
{
	wl_list_remove(&connection->link);
	wl_event_source_remove(connection->source);
	close(connection->descriptor);
	free(connection->backlog);
	free(connection);
}

static void
connection_send(Connection *connection, const char *text, size_t length)
{
	ssize_t sent = 0;

	if (connection->failed)
		return;
	if (!connection->backloglength) {
		sent = send(connection->descriptor, text, length, MSG_NOSIGNAL | MSG_DONTWAIT);
		if (sent < 0 && errno != EAGAIN && errno != EINTR) {
			connection_fail(connection);
			return;
		}
		if (sent < 0)
			sent = 0;
		if ((size_t)sent == length)
			return;
	}
	if (connection->backloglength + length - sent > BACKLOGLIMIT) {
		connection_fail(connection);
		return;
	}
	connection->backlog = realloc(connection->backlog, connection->backloglength + length - sent);
	if (!connection->backlog)
		die("wire: out of memory");
	memcpy(connection->backlog + connection->backloglength, text + sent, length - sent);
	connection->backloglength += length - sent;
	wl_event_source_fd_update(connection->source, WL_EVENT_READABLE | WL_EVENT_WRITABLE);
}

static void
connection_flush(Connection *connection)
{
	ssize_t sent = send(connection->descriptor, connection->backlog, connection->backloglength,
			MSG_NOSIGNAL | MSG_DONTWAIT);

	if (sent < 0) {
		if (errno != EAGAIN && errno != EINTR)
			connection_fail(connection);
		return;
	}
	connection->backloglength -= sent;
	memmove(connection->backlog, connection->backlog + sent, connection->backloglength);
	if (!connection->backloglength)
		wl_event_source_fd_update(connection->source, WL_EVENT_READABLE);
}

static void
broadcast(const char *text, size_t length)
{
	Connection *connection;
	wl_list_for_each(connection, &connections, link)
		connection_send(connection, text, length);
}

void
wire_send(Record *record)
{
	record_end(record);
	broadcast(record->text, record->length);
}

static Fact *
fact_find(const Record *record)
{
	size_t index;
	for (index = 0; index < factcount; index++)
		if (facts[index].keylength == record->keylength
				&& !memcmp(facts[index].line, record->text, record->keylength))
			return &facts[index];
	return NULL;
}

/* Stores the fact and sends it, unless it is unchanged. */
static void
fact_publish(Record *record)
{
	Fact *fact = fact_find(record);

	record_end(record);
	if (fact) {
		fact->generation = generation;
		if (fact->length == record->length && !memcmp(fact->line, record->text, record->length))
			return;
		free(fact->line);
	} else {
		if (factcount == factcapacity) {
			factcapacity = factcapacity ? 2 * factcapacity : 64;
			if (!(facts = realloc(facts, factcapacity * sizeof *facts)))
				die("wire: out of memory");
		}
		fact = &facts[factcount++];
		fact->keylength = record->keylength;
		fact->generation = generation;
	}
	if (!(fact->line = malloc(record->length)))
		die("wire: out of memory");
	memcpy(fact->line, record->text, record->length);
	fact->length = record->length;
	broadcast(record->text, record->length);
}

/* Every fact this publish did not repeat has ended: drop it. */
static void
fact_sweep(void)
{
	Record drop;
	size_t index = 0;

	while (index < factcount) {
		if (facts[index].generation == generation) {
			index++;
			continue;
		}
		record_begin(&drop, "drop");
		record_append(&drop, "\t", 1, 0);
		record_append(&drop, facts[index].line, facts[index].keylength, 0);
		wire_send(&drop);
		free(facts[index].line);
		memmove(&facts[index], &facts[index + 1], (--factcount - index) * sizeof *facts);
	}
}

static void
record_tags(Record *record, const char *key, uint32_t tags)
{
	char text[2 * TAGCOUNT + 1] = "";
	size_t length = 0;
	int index;

	for (index = 0; index < TAGCOUNT; index++)
		if (tags & 1u << index)
			length += snprintf(text + length, sizeof text - length, length ? ",%d" : "%d", index + 1);
	record_text(record, key, text);
}

static unsigned int
window_identifier(Client *client)
{
	return client ? client->identifier : 0;
}

static void
publish_monitor(Monitor *monitor)
{
	const char *name = monitor->wlr_output->name;
	uint32_t usedtags = 0, urgenttags = 0;
	char scale[16];
	Client *client;
	Record record;

	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor)
			continue;
		usedtags |= client->tags;
		if (client->isurgent)
			urgenttags |= client->tags;
	}

	record_begin(&record, "mon");
	record_subject(&record, name);
	record_number(&record, "w", monitor->geometry.width);
	record_number(&record, "h", monitor->geometry.height);
	snprintf(scale, sizeof scale, "%g", monitor->wlr_output->scale);
	record_text(&record, "scale", scale);
	fact_publish(&record);

	record_begin(&record, "ws");
	record_subject(&record, name);
	record_tags(&record, "used", usedtags);
	record_tags(&record, "sel", monitor->tagset[monitor->selectedtags]);
	record_tags(&record, "urgent", urgenttags);
	fact_publish(&record);

	record_begin(&record, "focus");
	record_subject(&record, name);
	record_number(&record, "win", window_identifier(focustop(monitor)));
	fact_publish(&record);
	record_begin(&record, "main");
	record_subject(&record, name);
	record_number(&record, "win", window_identifier(focusmain(monitor)));
	fact_publish(&record);

	record_begin(&record, "layout");
	record_subject(&record, name);
	record_text(&record, "name", monitor->layout[monitor->selectedlayout]->name);
	fact_publish(&record);
}

static void
publish_window(Client *client)
{
	char identifier[16];
	Record record;

	snprintf(identifier, sizeof identifier, "%u", client->identifier);
	record_begin(&record, "win");
	record_subject(&record, identifier);
	record_text(&record, "mon", client->monitor->wlr_output->name);
	record_number(&record, "ws", client->slot ? 0 : workspace_number(client->tags));
	if (!client->slot)
		record_number(&record, "pos", layout_position(client));
	record_text(&record, "app", client_get_appid(client));
	record_number(&record, "pid", client_get_pid(client));
	record_number(&record, "float", client->isfloating);
	record_number(&record, "full", client->isfullscreen);
	record_number(&record, "urgent", client->isurgent);
	record_text(&record, "slot", slotnames[client->slot]);
	record_text(&record, "title", client_get_title(client));
	fact_publish(&record);
}

static void
publish_slots(void)
{
	Record record;
	int slot;

	for (slot = SlotLeft; slot < SLOTCOUNT; slot++) {
		if (!*slot_app(slot))
			continue;
		record_begin(&record, "slot");
		record_subject(&record, slotnames[slot]);
		record_number(&record, "shown", slot_shown(slot));
		record_number(&record, "win", window_identifier(slot_window(slot)));
		fact_publish(&record);
	}
}

static const char *const kindnames[] = { "builtin", "run", "line" };

static void
publish_binds(void)
{
	char specification[128];
	const Key *key, *table;
	size_t count;
	Record record;

	table = bind_table(&count);
	for (key = table; key < table + count; key++) {
		bind_specification(key, specification, sizeof specification);
		record_begin(&record, "bind");
		record_subject(&record, specification);
		record_text(&record, "desc", key->description);
		record_text(&record, "kind", kindnames[bind_kind(key->value)]);
		fact_publish(&record);
	}
}

/* run= and line= are last and run to the end of the line, for fig-session. */
void
wire_key(const Key *key, int kind)
{
	char specification[128];
	Record record;

	bind_specification(key, specification, sizeof specification);
	record_begin(&record, "key");
	record_subject(&record, specification);
	record_text(&record, "event", "1");
	record_text(&record, kind == BindRun ? "run" : "line", key->value);
	wire_send(&record);
}

/* Publishes the whole picture; the fact table sends only what changed, and drops what ended. */
void
wire_publish(void)
{
	Monitor *monitor;
	Client *client;
	Record record;

	generation++;
	if (*displayname) {
		record_begin(&record, "display");
		record_subject(&record, displayname);
		fact_publish(&record);
	}
	if (selectedmonitor) {
		record_begin(&record, "seat");
		record_subject(&record, "seat0");
		record_text(&record, "mon", selectedmonitor->wlr_output->name);
		fact_publish(&record);
	}
	wl_list_for_each(monitor, &monitors, link)
		publish_monitor(monitor);
	wl_list_for_each(client, &clients, link)
		if (client->monitor)
			publish_window(client);
	publish_slots();
	publish_binds();
	fact_sweep();
}

static void
answer_error(const char *code, const char *reference, const char *verb, const char *message)
{
	Record record;

	record_begin(&record, "error");
	record_subject(&record, code);
	if (reference)
		record_text(&record, "ref", reference);
	if (verb)
		record_text(&record, "cmd", verb);
	record_text(&record, "msg", message);
	wire_send(&record);
}

static int
reference_valid(const char *reference)
{
	size_t length = strspn(reference,
			"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.");
	return length && length <= REFERENCELIMIT && !reference[length];
}

static void
command_run(char *line)
{
	char *verb = strsep(&line, "\t"), *field, *reference = NULL, *step = NULL;
	const char *message = NULL;
	Record answer;
	int status;

	if (*verb < 'A' || *verb > 'Z')
		return; /* not a command */
	while ((field = strsep(&line, "\t"))) {
		if (!strncmp(field, "ref=", 4))
			reference = field + 4;
		else if (!strncmp(field, "step=", 5))
			step = field + 5;
	}
	if (reference && !reference_valid(reference)) {
		answer_error("badarg", NULL, verb, "ref= is not a word of up to 32 bytes");
		return;
	}
	if (strcmp(verb, "WM_LINE")) {
		answer_error("badcmd", reference, verb, "unknown command");
		return;
	}
	if (!step || !*step) {
		answer_error("badarg", reference, verb, "no step=");
		return;
	}

	record_begin(&answer, "wm_done");
	record_text(&answer, "event", "1");
	if (reference)
		record_text(&answer, "ref", reference);
	record_text(&answer, "cmd", verb);
	status = step_run(step, &answer, &message);
	if (status == StepDone)
		wire_send(&answer);
	else
		answer_error(status == StepBadCommand ? "badcmd" : "badarg", reference, verb, message);
}

static void
connection_read(Connection *connection)
{
	ssize_t received = read(connection->descriptor, connection->input + connection->inputlength,
			sizeof connection->input - connection->inputlength);
	char *start, *newline;

	if (received == 0 || (received < 0 && errno != EAGAIN && errno != EINTR)) {
		connection->failed = 1;
		return;
	}
	if (received < 0)
		return;
	connection->inputlength += received;

	start = connection->input;
	while (!connection->failed
			&& (newline = memchr(start, '\n', connection->inputlength - (start - connection->input)))) {
		*newline = '\0';
		if (!connection->overlong)
			command_run(start);
		connection->overlong = 0;
		start = newline + 1;
	}
	connection->inputlength -= start - connection->input;
	memmove(connection->input, start, connection->inputlength);

	if (connection->inputlength == sizeof connection->input) {
		if (!connection->overlong)
			answer_error("toolong", NULL, NULL, "a line passed 1024 bytes");
		connection->overlong = 1;
		connection->inputlength = 0;
	}
}

static int
connection_handle(int descriptor, uint32_t mask, void *data)
{
	Connection *connection = data;

	if (mask & WL_EVENT_WRITABLE && !connection->failed)
		connection_flush(connection);
	if (mask & WL_EVENT_READABLE && !connection->failed)
		connection_read(connection);
	else if (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR))
		connection->failed = 1;
	if (connection->failed)
		connection_close(connection);
	return 0;
}

static int
connection_accept(int descriptor, uint32_t mask, void *data)
{
	static const char version[] = "version\t1\toranger\tproto=1\n", sync[] = "sync\tstate\n";
	Connection *connection;
	size_t index;
	int accepted = accept4(listener, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);

	if (accepted < 0)
		return 0;
	connection = ecalloc(1, sizeof *connection);
	connection->descriptor = accepted;
	connection->source = wl_event_loop_add_fd(event_loop, accepted, WL_EVENT_READABLE,
			connection_handle, connection);
	wl_list_insert(connections.prev, &connection->link);

	connection_send(connection, version, sizeof version - 1);
	for (index = 0; index < factcount; index++)
		connection_send(connection, facts[index].line, facts[index].length);
	connection_send(connection, sync, sizeof sync - 1);
	return 0;
}

/* A socket that still answers belongs to a live oranger: refuse to steal it. */
static int
socket_live(void)
{
	int probe = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	int live = probe >= 0 && !connect(probe, (struct sockaddr *)&address, sizeof address);
	if (probe >= 0)
		close(probe);
	return live;
}

void
wire_setup(const char *socketname)
{
	const char *directory = getenv("ORANGERDIR");
	char fallback[sizeof address.sun_path];

	if (!directory) {
		snprintf(fallback, sizeof fallback, "%s/oranger", getenv("XDG_RUNTIME_DIR"));
		directory = fallback;
	}
	if (mkdir(directory, 0700) < 0 && errno != EEXIST)
		die("wire: mkdir %s:", directory);
	if (snprintf(address.sun_path, sizeof address.sun_path, "%s/kipp", directory)
			>= (int)sizeof address.sun_path)
		die("wire: socket path too long: %s/kipp", directory);
	if (socket_live())
		die("wire: another oranger owns %s; set ORANGERDIR", address.sun_path);
	unlink(address.sun_path);

	if ((listener = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0)) < 0
			|| bind(listener, (struct sockaddr *)&address, sizeof address) < 0
			|| chmod(address.sun_path, 0600) < 0
			|| listen(listener, 16) < 0)
		die("wire: %s:", address.sun_path);
	listensource = wl_event_loop_add_fd(event_loop, listener, WL_EVENT_READABLE,
			connection_accept, NULL);

	snprintf(displayname, sizeof displayname, "%s", socketname);
	wire_publish();
}

void
wire_cleanup(void)
{
	Connection *connection, *next;

	wl_list_for_each_safe(connection, next, &connections, link)
		connection_close(connection);
	if (listener >= 0) {
		wl_event_source_remove(listensource);
		close(listener);
		unlink(address.sun_path);
		listener = -1;
	}
	while (factcount)
		free(facts[--factcount].line);
	free(facts);
	facts = NULL;
	factcapacity = 0;
}
