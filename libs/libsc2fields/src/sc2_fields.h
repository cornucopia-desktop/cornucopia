// sc2 fields: what an sc2 app shows plumer, and the inbox plumer sends lines into. Strict C99.
// ../docs/sc2-fields.md has the rules; this struct is the layout of the memfd named sc2-fields.
#ifndef SC2_FIELDS_H
#define SC2_FIELDS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC2_FIELDS_CAPACITY = 4194304,   // name=value\0 pairs
    SC2_INBOX_CAPACITY  = 16777216   // line\0feed
};

enum { SC2_FIELDS_MAGIC = 0x66326373, SC2_FIELDS_VERSION = 1 };  // magic is "sc2f" in memory

enum { SC2_INBOX_SENT, SC2_INBOX_BUSY, SC2_INBOX_TOO_BIG };

typedef struct {
    uint32_t magic, version;
    uint32_t sequence;                       // odd while the app writes fields
    uint32_t fields_length;
    uint32_t inbox_length;                   // 0 when empty; plumer writes it last
    uint8_t  page_rest[4076];
    char     fields[SC2_FIELDS_CAPACITY];
    char     inbox[SC2_INBOX_CAPACITY];
} sc2_fields;

// The app's side. Open once and keep it until exit.
// wake runs one tick of the app, from the inbox watcher thread when a line arrives.
sc2_fields *sc2_fields_open(void (*wake)(void));                           // 0 on failure
int         sc2_fields_set(sc2_fields *fields, const char *name, const char *value);  // value 0 removes; 0 when too big
const char *sc2_inbox_take(sc2_fields *fields, uint32_t *length);         // line\0feed until the next take; 0 when empty

// plumer's side.
sc2_fields *sc2_fields_attach(int32_t pid);                                // pid or a process under it; 0 when none
const char *sc2_fields_get(sc2_fields *fields, const char *name);          // valid until the next get; 0 when missing
// One writer at a time: two at once can both find the inbox empty and write over each other.
int         sc2_inbox_put(sc2_fields *fields, const char *line, const char *feed, uint32_t feed_length);
void        sc2_fields_detach(sc2_fields *fields);

#ifdef __cplusplus
}
#endif

#endif
