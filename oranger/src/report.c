/* oranger's state, retained on kippsrv's socket. Without kippsrv it dials again every two seconds. */
/* (hole oranger-socket :tags oranger :needs oranger-plain-dwl) dials kippsrv and writes its own claim; should serve kipp on $XDG_RUNTIME_DIR/oranger.sock and take oranger/* requests, with wm-oranger.lua shipped as a passthrough (decision 8). */
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "kipp.h"
#include "oranger.h"
#include "client.h"

#define REDIAL_MILLISECONDS 2000
#define TITLE_LENGTH 900 /* the rest of a kipp line is topic and key */

/* kippsrv takes retains only inside a claim, and reads claims from its folders at start */
static const char claim[] =
	"-- Written by oranger at start. oranger connects to kippsrv and retains these itself.\n"
	"source { name = \"oranger\", retains = {\"status/oranger\", \"focus\", \"tag/*\", \"layout/*\", \"title/*\", \"app/*\"} }\n";

static struct kipp_client *broker;
static struct wl_event_source *broker_source, *redial_timer;

static void dial(void);

static void
makedirectories(char *path)
{
	char *slash;

	for (slash = strchr(path + 1, '/'); slash; slash = strchr(slash + 1, '/')) {
		*slash = '\0';
		mkdir(path, 0755);
		*slash = '/';
	}
	mkdir(path, 0755);
}

static void
writeclaim(void)
{
	char path[PATH_MAX], existing[sizeof(claim)];
	const char *data = getenv("XDG_DATA_HOME");
	size_t length = 0;
	FILE *file;

	if (data && *data)
		snprintf(path, sizeof(path), "%s/kippsrv/sources.d", data);
	else if (getenv("HOME"))
		snprintf(path, sizeof(path), "%s/.local/share/kippsrv/sources.d", getenv("HOME"));
	else
		return;
	makedirectories(path);
	strncat(path, "/wm-oranger.lua", sizeof(path) - strlen(path) - 1);

	if ((file = fopen(path, "r"))) {
		length = fread(existing, 1, sizeof(existing), file);
		fclose(file);
		if (length == sizeof(claim) - 1 && !memcmp(existing, claim, length))
			return;
	}
	if (!(file = fopen(path, "w"))) {
		fprintf(stderr, "oranger: %s: %s\n", path, strerror(errno));
		return;
	}
	fputs(claim, file);
	fclose(file);
}

static void
hangup(void)
{
	wl_event_source_remove(broker_source);
	kipp_close(broker);
	broker = NULL;
	wl_event_source_timer_update(redial_timer, REDIAL_MILLISECONDS);
}

static void
sendrecord(struct kipp_record *record)
{
	const char *line = kipp_text(record);

	if (broker && line && kipp_send(broker, line) < 0)
		hangup();
}

static void
retainvalue(const char *topic, const char *key, const char *value)
{
	struct kipp_record record;

	kipp_begin(&record, "retain", topic);
	kipp_add(&record, key, "%.*s", TITLE_LENGTH, value);
	sendrecord(&record);
}

/* a retain with no payload deletes the value */
static void
forget(const char *topic)
{
	struct kipp_record record;

	kipp_begin(&record, "retain", topic);
	sendrecord(&record);
}

static int
readbroker(int descriptor, uint32_t mask, void *data)
{
	struct kipp_message message;
	const char *reason;
	int result;

	while ((result = kipp_receive(broker, &message)) == 1) {
		if (strcmp(message.verb, "error"))
			continue;
		reason = kipp_value(&message, "msg");
		fprintf(stderr, "oranger: kippsrv: %s %s\n", message.topic, reason ? reason : "");
	}
	if (result < 0 || mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR))
		hangup();
	return 0;
}

static int
redialnotify(void *data)
{
	dial();
	return 0;
}

static void
dial(void)
{
	char path[PATH_MAX];

	snprintf(path, sizeof(path), "%s/kippsrv.sock", getenv("XDG_RUNTIME_DIR"));
	if (!(broker = kipp_open(path, "oranger"))) {
		wl_event_source_timer_update(redial_timer, REDIAL_MILLISECONDS);
		return;
	}
	broker_source = wl_event_loop_add_fd(event_loop, kipp_descriptor(broker),
			WL_EVENT_READABLE, readbroker, NULL);
	kipp_will(broker, "retain\tstatus/oranger\tstate=offline");
	retainvalue("status/oranger", "state", "online");
	reportstatus();
}

void
reportstart(void)
{
	if (!getenv("XDG_RUNTIME_DIR"))
		return;
	writeclaim();
	redial_timer = wl_event_loop_add_timer(event_loop, redialnotify, NULL);
	dial();
}

/* the topics of kippsrv's wm-dwl.lua, so a reader takes either */
void
reportstatus(void)
{
	Monitor *monitor;
	Client *client;
	uint32_t occupied, urgent, bit;
	char topic[128], state[32];
	int tag;

	if (!broker)
		return;
	wl_list_for_each(monitor, &monitors, link) {
		const char *name = monitor->wlr_output->name;

		client = focustop(monitor);
		snprintf(topic, sizeof(topic), "title/%s", name);
		retainvalue(topic, "text", client ? client_get_title(client) : "");
		snprintf(topic, sizeof(topic), "app/%s", name);
		retainvalue(topic, "id", client ? client_get_appid(client) : "");
		snprintf(topic, sizeof(topic), "layout/%s", name);
		retainvalue(topic, "name", monitor->layoutsymbol);
		if (monitor == selectedmonitor)
			retainvalue("focus", "mon", name);

		monitortags(monitor, &occupied, &urgent);
		for (tag = 0; tag < TAGCOUNT; tag++) {
			bit = 1u << tag;
			state[0] = '\0';
			if (monitor->tagset[monitor->selectedtags] & bit)
				strcat(state, ",focused");
			if (occupied & bit)
				strcat(state, ",occupied");
			if (urgent & bit)
				strcat(state, ",urgent");
			snprintf(topic, sizeof(topic), "tag/%s/%d", name, tag + 1);
			if (state[0])
				retainvalue(topic, "state", state + 1);
			else
				forget(topic);
		}
	}
}

void
reportmonitorgone(Monitor *monitor)
{
	const char *name = monitor->wlr_output->name;
	char topic[128];
	int tag;

	snprintf(topic, sizeof(topic), "title/%s", name);
	forget(topic);
	snprintf(topic, sizeof(topic), "app/%s", name);
	forget(topic);
	snprintf(topic, sizeof(topic), "layout/%s", name);
	forget(topic);
	for (tag = 1; tag <= TAGCOUNT; tag++) {
		snprintf(topic, sizeof(topic), "tag/%s/%d", name, tag);
		forget(topic);
	}
}
