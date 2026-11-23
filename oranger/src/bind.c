/* See LICENSE file for copyright and license details. */
#include <strings.h>

#include "oranger.h"

/* caps and num lock never take part in a bind */
#define CLEANMASK(mask)         (mask & ~(WLR_MODIFIER_CAPS | WLR_MODIFIER_MOD2))
/* a bind runs a named action or a Lua function; the Lua reference sits in argument.integer */
#define ISLUA(k)  ((k)->action == NULL)
#define LUAREF(k) ((k)->argument.integer)
#define NOMOD 0x80000000u /* a real answer of "no modifiers", not a failure */

/* binds from the Lua config. While empty, keys[] is in charge. */
Key *luakeys;
size_t luakeycount;
void **owned;   /* strings and argvs the binds point at */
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
	while (luakeycount) {
		luakeycount--;
		if (ISLUA(&luakeys[luakeycount]))
			luadrop(LUAREF(&luakeys[luakeycount]));
	}
	while (ownedcount)
		free(owned[--ownedcount]);
	free(owned);
	free(luakeys);
	owned = NULL;
	luakeys = NULL;
	luakeycount = 0;
}

void
bindadd(uint32_t modifiers, xkb_keysym_t symbol, const char *action, Arg argument)
{
	Key *key = realloc(luakeys, (luakeycount + 1) * sizeof(*luakeys));
	if (!key)
		die("bindadd:");
	luakeys = key;
	key = &luakeys[luakeycount++];
	key->modifiers = modifiers;
	key->symbol = symbol;
	key->action = action;
	key->argument = argument;
}

/* so a later bind on the same key replaces an earlier one */
void
bindremove(uint32_t modifiers, xkb_keysym_t symbol)
{
	size_t index;
	for (index = luakeycount; index-- > 0;) {
		if (luakeys[index].modifiers != modifiers || luakeys[index].symbol != symbol)
			continue;
		if (ISLUA(&luakeys[index]))
			luadrop(LUAREF(&luakeys[index]));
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

int
keybinding(uint32_t modifiers, xkb_keysym_t symbol)
{
	/* an unknown action name behaves as unbound */
	const Action *action;
	const Key *key, *first = luakeycount ? luakeys : keys;
	const Key *last = luakeycount ? luakeys + luakeycount : keys + keycount;
	for (key = first; key < last; key++) {
		if (CLEANMASK(modifiers) != CLEANMASK(key->modifiers)
				|| xkb_keysym_to_lower(symbol) != xkb_keysym_to_lower(key->symbol))
			continue;
		dropxfocus();
		if (ISLUA(key)) {
			/* only a Lua bind has a NULL action */
			if (key < luakeys || key >= luakeys + luakeycount)
				continue;
			luacall(LUAREF(key));
			return 1;
		}
		if (!(action = actionbyname(key->action))) {
			fprintf(stderr, "oranger: no action named '%s'\n", key->action);
			return 0;
		}
		action->function(&key->argument);
		return 1;
	}
	return 0;
}

int
buttonbinding(uint32_t modifiers, unsigned int button)
{
	const Action *action;
	const Button *binding;
	for (binding = buttons; binding < buttons + buttoncount; binding++) {
		if (CLEANMASK(modifiers) != CLEANMASK(binding->modifiers)
				|| button != binding->button || !binding->action)
			continue;
		if (!(action = actionbyname(binding->action))) {
			fprintf(stderr, "oranger: no action named '%s'\n", binding->action);
			return 0;
		}
		action->function(&binding->argument);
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
