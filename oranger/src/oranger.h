/* See LICENSE file for copyright and license details. */
#include <errno.h>
#include <libinput.h>
#include <lua.h>
#include <math.h>
#include <regex.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <wayland-server-core.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_ext_foreign_toplevel_list_v1.h>
#include <wlr/types/wlr_fractional_scale_v1.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_keyboard_group.h>
#include <wlr/types/wlr_layer_shell_v1.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_session_lock_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <xkbcommon/xkbcommon.h>
#ifdef XWAYLAND
#include <wlr/xwayland.h>
#include <xcb/xcb.h>
#include <xcb/xcb_icccm.h>
#endif

#include "xdg-shell-protocol.h"
#include "util.h"

/* macros */
#define MAX(A, B)               ((A) > (B) ? (A) : (B))
#define MIN(A, B)               ((A) < (B) ? (A) : (B))
#define VISIBLEON(C, M)         ((M) && (C)->mon == (M) && ((C)->tags & (M)->tagset[(M)->seltags]))
#define LENGTH(X)               (sizeof X / sizeof X[0])
#define END(A)                  ((A) + LENGTH(A))
#define TAGCOUNT                (9) /* no greater than 31 */
#define TAGMASK                 ((1u << TAGCOUNT) - 1)
#define LISTEN(E, L, H)         wl_signal_add((E), ((L)->notify = (H), (L)))
#define LISTEN_STATIC(E, H)     do { struct wl_listener *_l = ecalloc(1, sizeof(*_l)); _l->notify = (H); wl_signal_add((E), _l); } while (0)
#define MAXLUALAYOUTS           16

/* enums */
enum { CurNormal, CurPressed, CurMove, CurResize }; /* cursor */
enum { XDGShell, LayerShell, X11 }; /* client types */
enum { LyrBg, LyrBottom, LyrTile, LyrFloat, LyrTop, LyrFS, LyrOverlay, LyrBlock, NUM_LAYERS }; /* scene layers */

typedef union {
	int i;
	uint32_t ui;
	float f;
	const void *v;
} Arg;

typedef struct {
	unsigned int mod;
	unsigned int button;
	const char *action;
	const Arg arg;
} Button;

typedef struct Monitor Monitor;
typedef struct {
	/* Must keep this field first */
	unsigned int type; /* XDGShell or X11* */

	Monitor *mon;
	struct wlr_scene_tree *scene;
	struct wlr_scene_rect *border[4]; /* top, bottom, left, right */
	struct wlr_scene_tree *scene_surface;
	struct wl_list link;
	struct wl_list flink;
	struct wlr_box geom; /* layout-relative, includes border */
	struct wlr_box prev; /* layout-relative, includes border */
	struct wlr_box bounds; /* only width and height are used */
	union {
		struct wlr_xdg_surface *xdg;
		struct wlr_xwayland_surface *xwayland;
	} surface;
	struct wlr_xdg_toplevel_decoration_v1 *decoration;
	struct wl_listener commit;
	struct wl_listener map;
	struct wl_listener maximize;
	struct wl_listener unmap;
	struct wl_listener destroy;
	struct wl_listener set_title;
	struct wl_listener fullscreen;
	struct wl_listener set_decoration_mode;
	struct wl_listener destroy_decoration;
#ifdef XWAYLAND
	struct wl_listener activate;
	struct wl_listener associate;
	struct wl_listener dissociate;
	struct wl_listener configure;
	struct wl_listener set_hints;
#endif
	unsigned int bw;
	uint32_t tags;
	int isfloating, isurgent, isfullscreen;
	int rulefloat; /* floating because a rule or the client said so */
	struct wlr_box anim; /* the box on screen, easing toward geom */
	uint32_t resize; /* configure serial of a pending resize */
	struct wlr_ext_foreign_toplevel_handle_v1 *foreign; /* for screen capture */
} Client;

typedef struct {
	uint32_t mod;
	xkb_keysym_t keysym;
	const char *action;
	Arg arg; /* not const, the Lua config builds these at runtime */
} Key;

typedef struct {
	struct wlr_keyboard_group *wlr_group;

	int nsyms;
	const xkb_keysym_t *keysyms; /* invalid if nsyms == 0 */
	uint32_t mods; /* invalid if nsyms == 0 */
	struct wl_event_source *key_repeat_source;

	struct wl_listener modifiers;
	struct wl_listener key;
	struct wl_listener destroy;
} KeyboardGroup;

typedef struct {
	/* Must keep this field first */
	unsigned int type; /* LayerShell */

	Monitor *mon;
	struct wlr_scene_tree *scene;
	struct wlr_scene_tree *popups;
	struct wlr_scene_layer_surface_v1 *scene_layer;
	struct wl_list link;
	int mapped;
	struct wlr_layer_surface_v1 *layer_surface;

	struct wl_listener destroy;
	struct wl_listener unmap;
	struct wl_listener surface_commit;
} LayerSurface;

typedef struct {
	const char *symbol;
	const char *name; /* what the Lua config calls it */
	void (*arrange)(Monitor *);
} Layout;

struct Monitor {
	struct wl_list link;
	struct wlr_output *wlr_output;
	struct wlr_scene_output *scene_output;
	struct wlr_scene_rect *fullscreen_bg; /* See createmon() for info */
	struct wl_listener frame;
	struct wl_listener destroy;
	struct wl_listener request_state;
	struct wl_listener destroy_lock_surface;
	struct wlr_session_lock_surface_v1 *lock_surface;
	struct wlr_box m; /* monitor area, layout-relative */
	struct wlr_box w; /* window area, layout-relative */
	struct wl_list layers[4]; /* LayerSurface.link */
	const Layout *lt[2];
	unsigned int seltags;
	unsigned int sellt;
	uint32_t tagset[2];
	float mfact;
	int gamma_lut_changed;
	int nmaster;
	char ltsymbol[16];
	int asleep;
};

typedef struct {
	const char *name;
	float mfact;
	int nmaster;
	float scale;
	const Layout *lt;
	enum wl_output_transform rr;
	int x, y;
} MonitorRule;

typedef struct {
	const char *id;
	const char *title;
	uint32_t tags;
	int isfloating;
	int monitor;
} Rule;

typedef enum {
	ARG_NONE,
	ARG_I,       /* arg->i,  a signed step */
	ARG_UI,      /* arg->ui, a vt number or a cursor mode */
	ARG_TAG,     /* arg->ui, a tag bitmask. Lua says 1, not 1 << 0 */
	ARG_F,       /* arg->f,  a fraction */
	ARG_LAYOUT,  /* arg->v,  const Layout * */
	ARG_CMD,     /* arg->v,  char *const *, an argv */
} ArgKind;

typedef struct {
	const char *name;
	void (*func)(const Arg *);
	ArgKind kind;
} Action;

/* oranger.window_rule(): regexes on app-id and title, and a property table */
typedef struct {
	regex_t id, title;
	int hasid, hastitle;
	int ref;            /* the property table */
} WindowRule;

/* oranger.monitor_rule(): a substring of the output name, and a property table */
typedef struct {
	char name[64];   /* empty means every monitor */
	int ref;
} MonRule;

typedef struct {
	regex_t *re;
	size_t n;
} Patterns;

/* defaults.c */
extern int sloppyfocus;
extern int bypass_surface_visibility;
extern unsigned int borderpx;
extern int gappx;
extern float rootcolor[4];
extern float bordercolor[4];
extern float focuscolor[4];
extern float urgentcolor[4];
extern float fullscreen_bg[4];
extern int anim_enabled;
extern int anim_divisor;
extern int anim_snap;
extern float active_opacity;
extern float inactive_opacity;
extern int log_level;
extern const Rule rules[];
extern const size_t rulecount;
extern const Layout layouts[];
extern const size_t layoutcount;
extern const MonitorRule monrules[];
extern const size_t monitorrulecount;
extern struct xkb_rule_names xkb_rules;
extern int repeat_rate;
extern int repeat_delay;
extern int tap_to_click;
extern int tap_and_drag;
extern int drag_lock;
extern int natural_scrolling;
extern int disable_while_typing;
extern int left_handed;
extern int middle_button_emulation;
extern enum libinput_config_scroll_method scroll_method;
extern enum libinput_config_click_method click_method;
extern uint32_t send_events_mode;
extern enum libinput_config_accel_profile accel_profile;
extern double accel_speed;
extern enum libinput_config_tap_button_map button_map;
extern const Key keys[];
extern const size_t keycount;
extern const Button buttons[];
extern const size_t buttoncount;

/* main.c */
extern struct wl_display *dpy;
extern struct wl_event_loop *event_loop;
extern struct wlr_scene *scene;
extern struct wlr_scene_tree *layers[NUM_LAYERS];
extern struct wlr_scene_tree *drag_icon;
extern struct wlr_ext_foreign_toplevel_list_v1 *foreign_list;
extern struct wlr_renderer *drw;
extern struct wlr_allocator *alloc;
extern struct wlr_session *session;
extern struct wl_list clients; /* tiling order */
extern struct wl_list fstack;  /* focus order */
extern struct wlr_idle_notifier_v1 *idle_notifier;
extern struct wlr_idle_inhibit_manager_v1 *idle_inhibit_mgr;
extern struct wlr_output_manager_v1 *output_mgr;
extern struct wlr_pointer_constraints_v1 *pointer_constraints;
extern struct wlr_relative_pointer_manager_v1 *relative_pointer_mgr;
extern struct wlr_cursor *cursor;
extern struct wlr_xcursor_manager *cursor_mgr;
extern struct wlr_scene_rect *root_bg;
extern struct wlr_scene_rect *locked_bg;
extern struct wlr_seat *seat;
extern KeyboardGroup *kb_group;
extern struct wlr_output_layout *output_layout;
extern struct wlr_box sgeom;
extern struct wl_list mons;
extern Monitor *selmon;
#ifdef XWAYLAND
extern struct wlr_xwayland *xwayland;
#endif
void printstatus(void);

/* output.c */
void createmon(struct wl_listener *listener, void *data);
Monitor *dirtomon(enum wlr_direction dir);
void outputmgrapply(struct wl_listener *listener, void *data);
void outputmgrtest(struct wl_listener *listener, void *data);
void powermgrsetmode(struct wl_listener *listener, void *data);
void updatemons(struct wl_listener *listener, void *data);
Monitor *xytomon(double x, double y);

/* layer.c */
void arrangelayers(Monitor *m);
void createlayersurface(struct wl_listener *listener, void *data);

/* lock.c */
extern int locked;
void destroylocksurface(struct wl_listener *listener, void *data);
void locksession(struct wl_listener *listener, void *data);

/* input.c */
extern unsigned int cursor_mode;
extern Client *grabc;
extern struct wlr_pointer **pointers;
extern size_t npointers;
void axisnotify(struct wl_listener *listener, void *data);
void buttonpress(struct wl_listener *listener, void *data);
void checkidleinhibitor(struct wlr_surface *exclude);
void createidleinhibitor(struct wl_listener *listener, void *data);
KeyboardGroup *createkeyboardgroup(void);
void createpointer(struct wlr_pointer *pointer);
void createpointerconstraint(struct wl_listener *listener, void *data);
void cursorframe(struct wl_listener *listener, void *data);
void destroykeyboardgroup(struct wl_listener *listener, void *data);
void inputdevice(struct wl_listener *listener, void *data);
void motionabsolute(struct wl_listener *listener, void *data);
void motionnotify(uint32_t time, struct wlr_input_device *device, double dx, double dy,
		double dx_unaccel, double dy_unaccel);
void motionrelative(struct wl_listener *listener, void *data);
void moveresize(const Arg *arg);
void requeststartdrag(struct wl_listener *listener, void *data);
void setcursor(struct wl_listener *listener, void *data);
void setcursorshape(struct wl_listener *listener, void *data);
void setpsel(struct wl_listener *listener, void *data);
void setsel(struct wl_listener *listener, void *data);
void startdrag(struct wl_listener *listener, void *data);
void virtualkeyboard(struct wl_listener *listener, void *data);
void virtualpointer(struct wl_listener *listener, void *data);

/* client.c */
extern void *exclusive_focus;
void capturerequest(struct wl_listener *listener, void *data);
void createdecoration(struct wl_listener *listener, void *data);
void createnotify(struct wl_listener *listener, void *data);
void createpopup(struct wl_listener *listener, void *data);
void focusclient(Client *c, int lift);
Client *focustop(Monitor *m);
void killclient(const Arg *arg);
void resize(Client *c, struct wlr_box geo, int interact);
void setfloating(Client *c, int floating);
void setfullscreen(Client *c, int fullscreen);
void setmon(Client *c, Monitor *m, uint32_t newtags);
void urgent(struct wl_listener *listener, void *data);
#ifdef XWAYLAND
void createnotifyx11(struct wl_listener *listener, void *data);
void xwaylandready(struct wl_listener *listener, void *data);
#endif

/* layout.c */
extern Layout lualayouts[MAXLUALAYOUTS];
extern char lualayoutnames[MAXLUALAYOUTS][32];
extern int lualayoutrefs[MAXLUALAYOUTS];
extern int nlualayouts;
extern int inlayout;
void arrange(Monitor *m);
void focusstack(const Arg *arg);
void incnmaster(const Arg *arg);
void luaarrange(Monitor *m);
void monocle(Monitor *m);
void setlayout(const Arg *arg);
void setmfact(const Arg *arg);
void tile(Monitor *m);
void togglefloating(const Arg *arg);
void togglefullscreen(const Arg *arg);
void zoom(const Arg *arg);

/* effect.c */
extern Patterns opaque, translucent;
int animate(Client *c);
int animstep(Monitor *m);
void applyopacity(Client *c, int focused);
void drawgeom(Client *c);
void patclear(Patterns *p);

/* rule.c */
extern WindowRule *wrules;
extern size_t nwrules;
extern MonRule *mrules;
extern size_t nmrules;
void applyrules(Client *c);
float mrulesapply(Monitor *m, const char *name);
void mrulesclear(void);
void wrulesclear(void);

/* step.c */
extern const Action actions[];
extern const size_t actioncount;
const Action *actionbyname(const char *name);
void quit(const Arg *arg);

/* bind.c */
extern Key *luakeys;
extern size_t nluakeys;
extern void **owned;
extern size_t nowned;
void bindadd(uint32_t mod, xkb_keysym_t sym, const char *action, Arg arg);
void bindclear(void);
void bindremove(uint32_t mod, xkb_keysym_t sym);
int buttonbinding(uint32_t mods, unsigned int button);
void dropxfocus(void);
void *keep(void *p);
int keybinding(uint32_t mods, xkb_keysym_t sym);
int parsekey(const char *spec, uint32_t *mod, xkb_keysym_t *sym);

/* config.c */
extern lua_State *L;
int field(lua_State *S, const char *k);
void luacall(int ref);
void luadrop(int ref);
void pushclient(lua_State *S, Client *c);
void pushmonitor(lua_State *S, Monitor *m);
void reload(const Arg *arg);
void scriptcleanup(void);
void scriptsetup(void);
int tocolor(lua_State *S, int idx, float out[4]);
