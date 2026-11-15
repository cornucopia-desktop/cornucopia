/* See LICENSE file for copyright and license details. */
#include <strings.h>

#include "oranger.h"

/* caps and num lock never take part in a bind */
#define CLEANMASK(mask)         (mask & ~(WLR_MODIFIER_CAPS | WLR_MODIFIER_MOD2))
/* a bind runs a named action or a Lua function; the Lua ref sits in arg.i */
#define ISLUA(k)  ((k)->action == NULL)
#define LUAREF(k) ((k)->arg.i)
#define NOMOD 0x80000000u /* a real answer of "no modifiers", not a failure */

/* binds from the Lua config. While empty, keys[] is in charge. */
Key *luakeys;
size_t nluakeys;
void **owned;   /* strings and argvs the binds point at */
size_t nowned;

void *
keep(void *p)
{
	void **o = realloc(owned, (nowned + 1) * sizeof(*owned));
	if (!o)
		die("keep:");
	owned = o;
	owned[nowned++] = p;
	return p;
}

void
bindclear(void)
{
	while (nluakeys) {
		nluakeys--;
		if (ISLUA(&luakeys[nluakeys]))
			luadrop(LUAREF(&luakeys[nluakeys]));
	}
	while (nowned)
		free(owned[--nowned]);
	free(owned);
	free(luakeys);
	owned = NULL;
	luakeys = NULL;
	nluakeys = 0;
}

void
bindadd(uint32_t mod, xkb_keysym_t sym, const char *action, Arg arg)
{
	Key *k = realloc(luakeys, (nluakeys + 1) * sizeof(*luakeys));
	if (!k)
		die("bindadd:");
	luakeys = k;
	k = &luakeys[nluakeys++];
	k->mod = mod;
	k->keysym = sym;
	k->action = action;
	k->arg = arg;
}

/* so a later bind on the same key replaces an earlier one */
void
bindremove(uint32_t mod, xkb_keysym_t sym)
{
	size_t i;
	for (i = nluakeys; i-- > 0;) {
		if (luakeys[i].mod != mod || luakeys[i].keysym != sym)
			continue;
		if (ISLUA(&luakeys[i]))
			luadrop(LUAREF(&luakeys[i]));
		memmove(&luakeys[i], &luakeys[i + 1],
				(nluakeys - i - 1) * sizeof(*luakeys));
		nluakeys--;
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
keybinding(uint32_t mods, xkb_keysym_t sym)
{
	/* an unknown action name behaves as unbound */
	const Action *a;
	const Key *k, *first = nluakeys ? luakeys : keys;
	const Key *last = nluakeys ? luakeys + nluakeys : keys + keycount;
	for (k = first; k < last; k++) {
		if (CLEANMASK(mods) != CLEANMASK(k->mod)
				|| xkb_keysym_to_lower(sym) != xkb_keysym_to_lower(k->keysym))
			continue;
		dropxfocus();
		if (ISLUA(k)) {
			/* only a Lua bind has a NULL action */
			if (k < luakeys || k >= luakeys + nluakeys)
				continue;
			luacall(LUAREF(k));
			return 1;
		}
		if (!(a = actionbyname(k->action))) {
			fprintf(stderr, "oranger: no action named '%s'\n", k->action);
			return 0;
		}
		a->func(&k->arg);
		return 1;
	}
	return 0;
}

int
buttonbinding(uint32_t mods, unsigned int button)
{
	const Action *a;
	const Button *b;
	for (b = buttons; b < buttons + buttoncount; b++) {
		if (CLEANMASK(mods) != CLEANMASK(b->mod)
				|| button != b->button || !b->action)
			continue;
		if (!(a = actionbyname(b->action))) {
			fprintf(stderr, "oranger: no action named '%s'\n", b->action);
			return 0;
		}
		a->func(&b->arg);
		return 1;
	}
	return 0;
}

static uint32_t
modbyname(const char *s)
{
	if (!strcasecmp(s, "SUPER") || !strcasecmp(s, "LOGO"))  return WLR_MODIFIER_LOGO;
	if (!strcasecmp(s, "SHIFT"))                            return WLR_MODIFIER_SHIFT;
	if (!strcasecmp(s, "CTRL") || !strcasecmp(s, "CONTROL"))return WLR_MODIFIER_CTRL;
	if (!strcasecmp(s, "ALT") || !strcasecmp(s, "MOD1"))    return WLR_MODIFIER_ALT;
	if (!strcasecmp(s, "CAPS"))                             return WLR_MODIFIER_CAPS;
	if (!strcasecmp(s, "MOD2"))                             return WLR_MODIFIER_MOD2;
	if (!strcasecmp(s, "MOD3"))                             return WLR_MODIFIER_MOD3;
	if (!strcasecmp(s, "MOD5"))                             return WLR_MODIFIER_MOD5;
	/* so "NONE + XF86AudioMute" works */
	if (!strcasecmp(s, "NONE"))                             return NOMOD;
	return 0;
}

/* "SUPER + SHIFT + Q" -> mods and a keysym */
int
parsekey(const char *spec, uint32_t *mod, xkb_keysym_t *sym)
{
	char buf[256], *tok, *last = NULL;
	uint32_t m = 0, one;

	if (strlen(spec) >= sizeof(buf))
		return 0;
	strcpy(buf, spec);

	/* every token but the last is a modifier; a misspelled one is an error */
	for (tok = buf;;) {
		char *plus = strchr(tok, '+');
		char *s = tok, *e = plus ? plus : tok + strlen(tok);

		while (s < e && (*s == ' ' || *s == '\t'))
			s++;
		while (e > s && (e[-1] == ' ' || e[-1] == '\t'))
			e--;
		if (s == e)
			return 0;
		*e = '\0';
		if (last) {
			if (!(one = modbyname(last)))
				return 0;
			m |= one == NOMOD ? 0 : one;
		}
		last = s;
		if (!plus)
			break;
		tok = plus + 1;
	}
	if (!last || (*sym = xkb_keysym_from_name(last, XKB_KEYSYM_CASE_INSENSITIVE))
			== XKB_KEY_NoSymbol)
		return 0;
	*mod = m;
	return 1;
}
