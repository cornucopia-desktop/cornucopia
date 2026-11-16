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
#define VISIBLEON(C, M)         ((M) && (C)->monitor == (M) && ((C)->tags & (M)->tagset[(M)->selectedtags]))
#define LENGTH(X)               (sizeof X / sizeof X[0])
#define END(A)                  ((A) + LENGTH(A))
#define TAGCOUNT                (9) /* no greater than 31 */
#define TAGMASK                 ((1u << TAGCOUNT) - 1)
#define LISTEN(E, L, H)         wl_signal_add((E), ((L)->notify = (H), (L)))
#define LISTEN_STATIC(E, H)     do { struct wl_listener *_l = ecalloc(1, sizeof(*_l)); _l->notify = (H); wl_signal_add((E), _l); } while (0)
#define MAXLUALAYOUTS           16
#define KIPPLINE                1024 /* kipp's line limit, newline included */
#define STEPWORDS               8

/* enums */
enum { CurNormal, CurPressed, CurMove, CurResize }; /* cursor */
enum { XDGShell, LayerShell, X11 }; /* client types */
enum { StepDone, StepBadCommand, StepBadArgument }; /* step_run */
enum { BindBuiltin, BindRun, BindLine }; /* bind_kind */
enum { SlotNone, SlotLeft, SlotRight, SlotBottom, SLOTCOUNT };
enum { LyrBg, LyrBottom, LyrTile, LyrFloat, LyrTop, LyrFS, LyrOverlay, LyrBlock, NUM_LAYERS }; /* scene layers */

typedef union {
	int integer;
	uint32_t unsignedinteger;
	float fraction;
	const void *pointer;
} Arg;

typedef struct {
	unsigned int modifiers;
	unsigned int button;
	void (*function)(const Arg *);
	const Arg argument;
} Button;

typedef struct Monitor Monitor;
typedef struct {
	/* Must keep this field first */
	unsigned int type; /* XDGShell or X11* */

	Monitor *monitor;
	struct wlr_scene_tree *scene;
	struct wlr_scene_rect *border[4]; /* top, bottom, left, right */
	struct wlr_scene_tree *scene_surface;
	struct wl_list link;
	struct wl_list focuslink;
	struct wlr_box geometry; /* layout-relative, includes border */
	struct wlr_box previous; /* layout-relative, includes border */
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
	unsigned int identifier; /* the wire's window id, never reused */
	int slot; /* SlotNone, or the slot that claimed it */
	unsigned int borderwidth;
	uint32_t tags;
	int isfloating, isurgent, isfullscreen;
	int rulefloat; /* floating because a rule or the client said so */
	struct wlr_box animation; /* the box on screen, easing toward geometry */
	uint32_t resize; /* configure serial of a pending resize */
	struct wlr_ext_foreign_toplevel_handle_v1 *foreign; /* for screen capture */
} Client;

typedef struct {
	uint32_t modifiers;
	xkb_keysym_t symbol;
	const char *value;       /* a builtin step, a launch or a line; see bind_kind */
	const char *description;
} Key;

typedef struct {
	struct wlr_keyboard_group *wlr_group;

	int symbolcount;
	const xkb_keysym_t *symbols; /* invalid if symbolcount == 0 */
	uint32_t modifiermask; /* invalid if symbolcount == 0 */
	struct wl_event_source *key_repeat_source;

	struct wl_listener modifiers;
	struct wl_listener key;
	struct wl_listener destroy;
} KeyboardGroup;

typedef struct {
	/* Must keep this field first */
	unsigned int type; /* LayerShell */

	Monitor *monitor;
	struct wlr_scene_tree *scene;
	struct wlr_scene_tree *popups;
	struct wlr_scene_layer_surface_v1 *scene_layer;
	struct wl_list link;
	int mapped;
	int slot; /* SlotNone, or the slot that claimed it */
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
	struct wlr_scene_rect *fullscreen_background; /* See createmon() for info */
	struct wl_listener frame;
	struct wl_listener destroy;
	struct wl_listener request_state;
	struct wl_listener destroy_lock_surface;
	struct wlr_session_lock_surface_v1 *lock_surface;
	struct wlr_box geometry; /* monitor area, layout-relative */
	struct wlr_box windowarea; /* window area, layout-relative */
	struct wlr_box mainarea; /* the window area less the shown side slots: what a layout fills */
	struct wl_list layers[4]; /* LayerSurface.link */
	const Layout *layout[2];
	unsigned int selectedtags;
	unsigned int selectedlayout;
	uint32_t tagset[2];
	float masterfactor;
	int gamma_table_changed;
	int mastercount;
	char layoutsymbol[16];
	int asleep;
};

typedef struct {
	const char *name;
	float masterfactor;
	int mastercount;
	float scale;
	const Layout *layout;
	enum wl_output_transform transform;
	int x, y;
} MonitorRule;

typedef struct {
	const char *id;
	const char *title;
	uint32_t tags;
	int isfloating;
	int monitor;
} Rule;

/* oranger.window_rule(): regexes on app-id and title, and a property table */
typedef struct {
	regex_t id, title;
	int hasid, hastitle;
	int reference;            /* the property table */
} WindowRule;

/* oranger.monitor_rule(): a substring of the output name, and a property table */
typedef struct {
	char name[64];   /* empty means every monitor */
	int reference;
} MonRule;

typedef struct {
	regex_t *expressions;
	size_t count;
} Patterns;

/* one kipp line being built */
typedef struct {
	char text[KIPPLINE];
	size_t length;
	size_t keylength; /* kind and subject */
	int truncated;
} Record;

/* one step being run: its words after the verb, and its answer */
typedef struct {
	char *words[STEPWORDS];
	int count;
	Record *answer;      /* wm_done so far; a builtin adds its attributes */
	const char *message; /* why it failed */
} Step;

/* where an address points: a workspace on a monitor, and a window in its # order */
typedef struct {
	Monitor *monitor;
	int workspace; /* 1 to TAGCOUNT, or 0 for a slot */
	int position;  /* 1 on; may be past the end, where a moved window goes last */
	Client *client; /* the window there, or the last one past the end; NULL on an empty workspace */
	LayerSurface *layer; /* a slot's layer surface, instead of a window */
	int every;      /* #*: every window on the workspace, from position 1 */
} Location;

/* defaults.c */
extern int sloppyfocus;
extern int bypass_surface_visibility;
extern unsigned int borderpixels;
extern int gappixels;
extern float rootcolor[4];
extern float bordercolor[4];
extern float focuscolor[4];
extern float urgentcolor[4];
extern float fullscreen_background[4];
extern int animation_enabled;
extern int animation_divisor;
extern int animation_snap;
extern float active_opacity;
extern float inactive_opacity;
extern int log_level;
extern const Rule rules[];
extern const size_t rulecount;
extern const Layout layouts[];
extern const size_t layoutcount;
extern const MonitorRule monitorrules[];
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
extern enum libinput_config_accel_profile acceleration_profile;
extern double acceleration_speed;
extern enum libinput_config_tap_button_map button_map;
extern float slotaspect;   /* the main area's shape with the side slots out */
extern float bottomheight; /* the bottom slot's share of the main area's height */
extern const Key keys[];
extern const size_t keycount;
extern const Button buttons[];
extern const size_t buttoncount;

/* main.c */
extern struct wl_display *display;
extern struct wl_event_loop *event_loop;
extern struct wlr_scene *scene;
extern struct wlr_scene_tree *layers[NUM_LAYERS];
extern struct wlr_scene_tree *drag_icon;
extern struct wlr_ext_foreign_toplevel_list_v1 *foreign_list;
extern struct wlr_renderer *renderer;
extern struct wlr_allocator *allocator;
extern struct wlr_session *session;
extern struct wl_list clients; /* tiling order */
extern struct wl_list focusorder;  /* focus order */
extern struct wlr_idle_notifier_v1 *idle_notifier;
extern struct wlr_idle_inhibit_manager_v1 *idle_inhibit_manager;
extern struct wlr_output_manager_v1 *output_manager;
extern struct wlr_pointer_constraints_v1 *pointer_constraints;
extern struct wlr_relative_pointer_manager_v1 *relative_pointer_manager;
extern struct wlr_cursor *cursor;
extern struct wlr_xcursor_manager *cursor_manager;
extern struct wlr_scene_rect *root_background;
extern struct wlr_scene_rect *locked_background;
extern struct wlr_seat *seat;
extern KeyboardGroup *keyboard_group;
extern struct wlr_output_layout *output_layout;
extern struct wlr_box screengeometry;
extern struct wl_list monitors;
extern Monitor *selectedmonitor;
#ifdef XWAYLAND
extern struct wlr_xwayland *xwayland;
#endif

/* output.c */
void createmon(struct wl_listener *listener, void *data);
Monitor *dirtomon(enum wlr_direction direction);
void outputmgrapply(struct wl_listener *listener, void *data);
void outputmgrtest(struct wl_listener *listener, void *data);
void powermgrsetmode(struct wl_listener *listener, void *data);
void updatemons(struct wl_listener *listener, void *data);
Monitor *xytomon(double layoutx, double layouty);

/* layer.c */
void arrangelayers(Monitor *monitor);
void createlayersurface(struct wl_listener *listener, void *data);
void focuslayer(LayerSurface *layer);

/* lock.c */
extern int locked;
void destroylocksurface(struct wl_listener *listener, void *data);
void locksession(struct wl_listener *listener, void *data);

/* input.c */
extern unsigned int cursor_mode;
extern Client *grabclient;
extern struct wlr_pointer **pointers;
extern size_t pointercount;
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
void motionnotify(uint32_t time, struct wlr_input_device *device, double deltax, double deltay,
		double deltax_unaccelerated, double deltay_unaccelerated);
void motionrelative(struct wl_listener *listener, void *data);
void moveresize(const Arg *argument);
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
void focusclient(Client *client, int lift);
Client *focustop(Monitor *monitor);
void resize(Client *client, struct wlr_box geometry, int interact);
void setfloating(Client *client, int floating);
void setfullscreen(Client *client, int fullscreen);
void setmon(Client *client, Monitor *monitor, uint32_t newtags);
void urgent(struct wl_listener *listener, void *data);
#ifdef XWAYLAND
void createnotifyx11(struct wl_listener *listener, void *data);
void xwaylandready(struct wl_listener *listener, void *data);
#endif

/* layout.c */
extern Layout lualayouts[MAXLUALAYOUTS];
extern char lualayoutnames[MAXLUALAYOUTS][32];
extern int lualayoutreferences[MAXLUALAYOUTS];
extern int lualayoutcount;
extern int inlayout;
void arrange(Monitor *monitor);
int layout_count(Monitor *monitor, int workspace);
int layout_position(Client *client);
Client *layout_window(Monitor *monitor, int workspace, int position);
void luaarrange(Monitor *monitor);
void monocle(Monitor *monitor);
void setlayout(const Arg *argument);
void tile(Monitor *monitor);
void togglefloating(const Arg *argument);
int workspace_number(uint32_t tags);

/* slot.c */
extern const char *const slotnames[SLOTCOUNT];
Client *focusmain(Monitor *monitor);
void slot_arrange(Monitor *monitor);
const char *slot_app(int slot);
int slot_claim(Client *client);
int slot_claim_layer(LayerSurface *layer);
LayerSurface *slot_layer(int slot);
void slot_release_layer(LayerSurface *layer);
void slot_configure(int slot, const char *app);
int slot_named(const char *name);
void slot_release(Client *client);
int slot_shown(int slot);
void slot_toggle(int slot, int shown);
Client *slot_window(int slot);

/* address.c */
int address_resolve(const char *text, Location *location, const char **message);

/* effect.c */
extern Patterns opaque, translucent;
int animate(Client *client);
int animstep(Monitor *monitor);
void applyopacity(Client *client, int focused);
void drawgeom(Client *client);
void patclear(Patterns *patterns);

/* rule.c */
extern WindowRule *luawindowrules;
extern size_t luawindowrulecount;
extern MonRule *luamonitorrules;
extern size_t luamonitorrulecount;
void applyrules(Client *client);
float mrulesapply(Monitor *monitor, const char *name);
void mrulesclear(void);
void wrulesclear(void);

/* step.c */
void quit(const Arg *argument);
int step_builtin(const char *name);
int step_known(const char *step);
int step_run(const char *step, Record *answer, const char **message);

/* bind.c */
extern Key *luakeys;
extern size_t luakeycount;
extern void **owned; /* strings the binds and the keymap point at */
extern size_t ownedcount;
void bindadd(uint32_t modifiers, xkb_keysym_t symbol, const char *value, const char *description);
int bind_kind(const char *value);
void bind_specification(const Key *key, char *buffer, size_t size);
const Key *bind_table(size_t *count);
void bindclear(void);
void bindremove(uint32_t modifiers, xkb_keysym_t symbol);
int buttonbinding(uint32_t modifiers, unsigned int button);
void dropxfocus(void);
void *keep(void *pointer);
int keybinding(uint32_t modifiers, xkb_keysym_t symbol);
int parsekey(const char *specification, uint32_t *modifiers, xkb_keysym_t *symbol);

/* config.c */
extern lua_State *lua;
int field(lua_State *stack, const char *key);
int luabuiltin_find(const char *name);
int luabuiltin_run(const char *name, Step *step);
void luadrop(int reference);
int luarun(int argumentcount, int resultcount);
void pushclient(lua_State *stack, Client *client);
void pushmonitor(lua_State *stack, Monitor *monitor);
void reload(const Arg *argument);
void scriptcleanup(void);
void scriptsetup(void);
int tocolor(lua_State *stack, int index, float out[4]);

/* wire.c */
void record_begin(Record *record, const char *kind);
void record_number(Record *record, const char *key, long value);
void record_subject(Record *record, const char *subject);
void record_text(Record *record, const char *key, const char *value);
void wire_cleanup(void);
void wire_key(const Key *key, int kind);
void wire_publish(void);
void wire_send(Record *record);
void wire_setup(const char *socketname);
