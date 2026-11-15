/* See LICENSE file for copyright and license details. */
#include <strings.h>
#include <wlr/backend/session.h>

#include "oranger.h"

/* caps and num lock never take part in a bind */
#define CLEANMASK(mask)         (mask & ~(WLR_MODIFIER_CAPS | WLR_MODIFIER_MOD2))
#define NOMOD 0x80000000u /* a real answer of "no modifiers", not a failure */

/* binds from the Lua config. While empty, keys[] is in charge. */
Key *luakeys;
size_t luakeycount;
void **owned;
size_t ownedcount;

void *
keep(void *pointer)
{
	void **grown = realloc(owned, (ownedcount + 1) * sizeof(*owned));
	if (!grown)
		die("keep:");
	owned = grown;
	owned[ownedcount++] = pointer;
	return pointer;
}

void
bindclear(void)
{
	while (ownedcount)
		free(owned[--ownedcount]);
	free(owned);
	free(luakeys);
	owned = NULL;
	luakeys = NULL;
	luakeycount = 0;
}

void
bindadd(uint32_t modifiers, xkb_keysym_t symbol, const char *value, const char *description)
{
	Key *key = realloc(luakeys, (luakeycount + 1) * sizeof(*luakeys));
	if (!key)
		die("bindadd:");
	luakeys = key;
	key = &luakeys[luakeycount++];
	key->modifiers = modifiers;
	key->symbol = symbol;
	key->value = keep(strdup(value));
	key->description = keep(strdup(description));
}

/* so a later bind on the same key replaces an earlier one */
void
bindremove(uint32_t modifiers, xkb_keysym_t symbol)
{
	size_t index;
	for (index = luakeycount; index-- > 0;) {
		if (luakeys[index].modifiers != modifiers || luakeys[index].symbol != symbol)
			continue;
		memmove(&luakeys[index], &luakeys[index + 1],
				(luakeycount - index - 1) * sizeof(*luakeys));
		luakeycount--;
	}
}

/* an unmanaged X window keeps the keyboard until it unmaps, and Wine keeps
 * some mapped for a game's whole life. A bind or a click takes it back. */
void
dropxfocus(void)
{
	if (exclusive_focus && *(unsigned int *)exclusive_focus != LayerShell)
		exclusive_focus = NULL;
}

/* The table in charge: the Lua config's binds, or the defaults while it has none. */
const Key *
bind_table(size_t *count)
{
	*count = luakeycount ? luakeycount : keycount;
	return luakeycount ? luakeys : keys;
}

/* A lone :builtin runs here; no ':', $pl_ or chain outside quotes is a launch;
 * the rest is a line for plumer. A doubt is a line: a misread launch blocks plumer. */
int
bind_kind(const char *value)
{
	const char *character;
	char quote = 0;
	int colons = 0;

	for (character = value; *character; character++) {
		if (quote) {
			quote = *character == quote ? 0 : quote;
			continue;
		}
		if (*character == '"' || *character == '\'')
			quote = *character;
		else if (*character == '|' || (*character == '&' && character[1] == '&') || !strncmp(character, "$pl_", 4))
			return BindLine;
		else if (*character == ':')
			colons++;
	}
	if (!colons)
		return BindRun;
	return colons == 1 && step_known(value) ? BindBuiltin : BindLine;
}

/* "super+shift+Return": lowercase modifiers in a fixed order, then the keysym name */
void
bind_specification(const Key *key, char *buffer, size_t size)
{
	static const struct { uint32_t mask; const char *name; } modifiers[] = {
		{ WLR_MODIFIER_LOGO, "super" }, { WLR_MODIFIER_CTRL, "ctrl" },
		{ WLR_MODIFIER_ALT, "alt" }, { WLR_MODIFIER_SHIFT, "shift" },
		{ WLR_MODIFIER_MOD3, "mod3" }, { WLR_MODIFIER_MOD5, "mod5" },
	};
	size_t index, length = 0;

	for (index = 0; index < LENGTH(modifiers) && length < size; index++)
		if (key->modifiers & modifiers[index].mask)
			length += snprintf(buffer + length, size - length, "%s+", modifiers[index].name);
	if (length < size)
		xkb_keysym_get_name(key->symbol, buffer + length, size - length);
}

static void
bind_run(const Key *key)
{
	const char *message;
	Record answer;
	int kind = bind_kind(key->value);

	if (kind != BindBuiltin) {
		wire_key(key, kind);
		return;
	}
	record_begin(&answer, "wm_done");
	if (step_run(key->value, &answer, &message) != StepDone)
		fprintf(stderr, "oranger: %s: %s\n", key->value, message);
}

int
keybinding(uint32_t modifiers, xkb_keysym_t symbol)
{
	const Key *key, *table;
	size_t count;

	/* built in, so no config can take away the way off the seat */
	if (symbol >= XKB_KEY_XF86Switch_VT_1 && symbol <= XKB_KEY_XF86Switch_VT_12) {
		if (session)
			wlr_session_change_vt(session, symbol - XKB_KEY_XF86Switch_VT_1 + 1);
		return 1;
	}
	table = bind_table(&count);
	for (key = table; key < table + count; key++) {
		if (CLEANMASK(modifiers) != CLEANMASK(key->modifiers)
				|| xkb_keysym_to_lower(symbol) != xkb_keysym_to_lower(key->symbol))
			continue;
		dropxfocus();
		bind_run(key);
		return 1;
	}
	return 0;
}

int
buttonbinding(uint32_t modifiers, unsigned int button)
{
	const Button *binding;
	for (binding = buttons; binding < buttons + buttoncount; binding++) {
		if (CLEANMASK(modifiers) != CLEANMASK(binding->modifiers) || button != binding->button)
			continue;
		binding->function(&binding->argument);
		return 1;
	}
	return 0;
}

static uint32_t
modbyname(const char *name)
{
	if (!strcasecmp(name, "SUPER") || !strcasecmp(name, "LOGO"))  return WLR_MODIFIER_LOGO;
	if (!strcasecmp(name, "SHIFT"))                            return WLR_MODIFIER_SHIFT;
	if (!strcasecmp(name, "CTRL") || !strcasecmp(name, "CONTROL"))return WLR_MODIFIER_CTRL;
	if (!strcasecmp(name, "ALT") || !strcasecmp(name, "MOD1"))    return WLR_MODIFIER_ALT;
	if (!strcasecmp(name, "CAPS"))                             return WLR_MODIFIER_CAPS;
	if (!strcasecmp(name, "MOD2"))                             return WLR_MODIFIER_MOD2;
	if (!strcasecmp(name, "MOD3"))                             return WLR_MODIFIER_MOD3;
	if (!strcasecmp(name, "MOD5"))                             return WLR_MODIFIER_MOD5;
	/* so "NONE + XF86AudioMute" works */
	if (!strcasecmp(name, "NONE"))                             return NOMOD;
	return 0;
}

/* "SUPER + SHIFT + Q" -> modifiers and a keysym */
int
parsekey(const char *specification, uint32_t *modifiers, xkb_keysym_t *symbol)
{
	char buffer[256], *token, *last = NULL;
	uint32_t mask = 0, modifier;

	if (strlen(specification) >= sizeof(buffer))
		return 0;
	strcpy(buffer, specification);

	/* every token but the last is a modifier; a misspelled one is an error */
	for (token = buffer;;) {
		char *plus = strchr(token, '+');
		char *start = token, *end = plus ? plus : token + strlen(token);

		while (start < end && (*start == ' ' || *start == '\t'))
			start++;
		while (end > start && (end[-1] == ' ' || end[-1] == '\t'))
			end--;
		if (start == end)
			return 0;
		*end = '\0';
		if (last) {
			if (!(modifier = modbyname(last)))
				return 0;
			mask |= modifier == NOMOD ? 0 : modifier;
		}
		last = start;
		if (!plus)
			break;
		token = plus + 1;
	}
	if (!last || (*symbol = xkb_keysym_from_name(last, XKB_KEYSYM_CASE_INSENSITIVE))
			== XKB_KEY_NoSymbol)
		return 0;
	*modifiers = mask;
	return 1;
}
