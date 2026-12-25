/* See LICENSE file for copyright and license details. */
#include <getopt.h>
#include <libinput.h>
#include <linux/input-event-codes.h>
#include <math.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wayland-server-core.h>
#include <wlr/backend.h>
#include <wlr/backend/libinput.h>
#include <wlr/interfaces/wlr_output.h>
#include <wlr/render/allocator.h>
#include <wlr/render/color.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/types/wlr_alpha_modifier_v1.h>
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_cursor_shape_v1.h>
#include <wlr/types/wlr_data_control_v1.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_drm.h>
#include <wlr/types/wlr_export_dmabuf_v1.h>
#include <wlr/types/wlr_fractional_scale_v1.h>
#include <wlr/types/wlr_gamma_control_v1.h>
#include <wlr/types/wlr_idle_inhibit_v1.h>
#include <wlr/types/wlr_idle_notify_v1.h>
#include <wlr/types/wlr_input_device.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_keyboard_group.h>
#include <wlr/types/wlr_layer_shell_v1.h>
#include <wlr/types/wlr_linux_dmabuf_v1.h>
#include <wlr/types/wlr_linux_drm_syncobj_v1.h>
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_output_management_v1.h>
#include <wlr/types/wlr_output_power_management_v1.h>
#include <wlr/types/wlr_pointer.h>
#include <wlr/types/wlr_pointer_constraints_v1.h>
#include <wlr/types/wlr_presentation_time.h>
#include <wlr/types/wlr_primary_selection.h>
#include <wlr/types/wlr_primary_selection_v1.h>
#include <wlr/types/wlr_relative_pointer_v1.h>
#include <wlr/types/wlr_scene.h>
#include <wlr/types/wlr_screencopy_v1.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_server_decoration.h>
#include <wlr/types/wlr_session_lock_v1.h>
#include <wlr/types/wlr_single_pixel_buffer_v1.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_virtual_keyboard_v1.h>
#include <wlr/types/wlr_virtual_pointer_v1.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_xdg_activation_v1.h>
#include <wlr/types/wlr_xdg_decoration_v1.h>
#include <wlr/types/wlr_xdg_foreign_registry.h>
#include <wlr/types/wlr_xdg_foreign_v1.h>
#include <wlr/types/wlr_xdg_foreign_v2.h>
#include <wlr/types/wlr_xdg_output_v1.h>
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/util/log.h>
#include <wlr/util/region.h>
#include <xkbcommon/xkbcommon.h>
#ifdef XWAYLAND
#include <wlr/xwayland.h>
#include <xcb/xcb.h>
#include <xcb/xcb_icccm.h>
#endif

#include "xdg-shell-protocol.h"
#include "font.h"
#include "lock.h"
#include "raster.h"
#include "shapes.h"
#include "util.h"

/* macros */
#define MAX(A, B)               ((A) > (B) ? (A) : (B))
#define MIN(A, B)               ((A) < (B) ? (A) : (B))
#define CLEANMASK(mask)         (mask & ~WLR_MODIFIER_CAPS)
#define VISIBLEON(C, M)         ((M) && (C)->monitor == (M) && ((M)->showsall || (C)->tag == (M)->tag))
#define LENGTH(X)               (sizeof X / sizeof X[0])
#define END(A)                  ((A) + LENGTH(A))
#define TAGCOUNT                (9)
#define TAGMASK                 ((1u << TAGCOUNT) - 1)
#define ONETAG(T)               ((T) && !((T) & ((T) - 1)))
#define URIMAX                  (7 + 3 * PATH_MAX + 1) /* file:// and a path, every byte escaped */
#define LISTEN(E, L, H)         wl_signal_add((E), ((L)->notify = (H), (L)))
#define LISTEN_STATIC(E, H)     do { struct wl_listener *_l = ecalloc(1, sizeof(*_l)); _l->notify = (H); wl_signal_add((E), _l); } while (0)

/* enums */
enum { CurNormal, CurPressed, CurMove, CurResize, CurItem }; /* cursor; CurItem: a tray item held */
enum { XDGShell, LayerShell, X11 }; /* client types */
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
	Arg argument;
} Button;

/* work that may block, done on the worker's thread and then handed back to the main one */
typedef struct Job Job;
struct Job {
	struct wl_list link; /* while waiting */
	int waiting;
	void (*work)(Job *job); /* on the worker's thread */
	void (*done)(Job *job); /* on the main thread; the job is its to free */
};

/* a place filled with one color or with pixels */
typedef struct {
	struct wlr_scene_tree *tree;
	struct wlr_scene_rect *color;
	struct wlr_scene_buffer *pixels;
} Pane;

typedef struct {
	uint32_t codepoint;
	uint8_t *coverage; /* a cell of the font's; NULL while the slot is unused */
} Glyph;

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
	struct wl_listener set_appid;
	struct wl_listener set_parent;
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
	unsigned int borderwidth;
	uint32_t tag; /* one bit */
	unsigned int number; /* names its client/NUMBER fact; set when mapped */
	int isurgent, isfullscreen;
	uint32_t resize; /* configure serial of a pending resize */
	float opacity; /* its app id's (opacity ...) form's, else 1 */
} Client;

typedef struct {
	uint32_t modifiers;
	xkb_keysym_t symbol;
	void (*function)(const Arg *);
	Arg argument;
} Key;

typedef struct {
	struct wlr_keyboard_group *wlr_group;

	int repeating; /* a bound key is held */
	xkb_keysym_t symbol; /* the held key's, while repeating */
	uint32_t modifiermask; /* while repeating */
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
	struct wlr_scene_rect *border[4]; /* top, bottom, left, right; outside the surface */
	struct wl_list link;
	int mapped;
	struct wlr_layer_surface_v1 *layer_surface;
	int framed; /* a (border ...) form names it */

	struct wl_listener destroy;
	struct wl_listener unmap;
	struct wl_listener surface_commit;
} LayerSurface;

enum { TrayLeft, TrayRight };
enum { HoldsTray, HoldsApp, HoldsNothing }; /* what a side's :holds names */
enum { ToggleFocused, ToggleAll };
enum { ClickOpen = 1, ClickRequest = 2 }; /* what a click on a tray item does; both may */
enum { SwitchOn, SwitchOff, SwitchToggle }; /* what (:nightlight ...) and (:stayawake ...) take */

/* A word of a config or a request, and what it stands for; a table of them ends in a NULL name. */
typedef struct {
	const char *name;
	int value;
} Choice;

/* a (left ...) or (right ...) form */
typedef struct {
	int holds;
	char app[256]; /* a namespace glob, for HoldsApp */
} SideForm;

typedef struct {
	struct wlr_box box; /* layout-relative; placed while hidden too */
	float scale; /* the monitor's, when placed */
	Pane pane;
	int hidden;
	int stale; /* drawn again at the monitor's next frame it is shown at */
} Tray;

enum { SourceImage, SourceFolder, SourceList, SourceColor, SourceBuiltin }; /* a wallpaper's :image, :folder, :list or :color; or built in */
enum { BuiltinOrangeSlices };
enum { FitFill, FitFit, FitCenter, FitTile, FitStretch };
enum { OrderName, OrderShuffle };

/* a (wallpaper ...) form */
typedef struct {
	char name[64];
	int source;
	char path[4096]; /* full; for an :image, :folder or :list */
	int builtin; /* for one built in */
	uint32_t color; /* RGBA, for a :color */
	int seconds; /* :sec-delay, for a :folder or a :list */
	int fit;
	int order;
} WallpaperForm;

/* a monitor's wallpaper; its slideshow steps through paths */
typedef struct {
	Pane pane;
	struct wl_event_source *timer;
	int hasform;
	WallpaperForm form;
	char **paths; /* a :folder's or :list's, in the order shown */
	size_t pathcount, position;
	int drawn; /* its file, built-in image or color is shown, or being read */
	char path[4096]; /* the file shown, or being read */
	int width, height; /* the pixels it is drawn at; none while the monitor is disabled */
	unsigned long serial; /* the latest read's; an older read is dropped */
} Wallpaper;

struct Monitor {
	struct wl_list link;
	struct wlr_output *wlr_output;
	struct wlr_scene_output *scene_output;
	struct wl_listener frame;
	struct wl_listener destroy;
	struct wl_listener request_state;
	struct wl_listener destroy_lock_surface;
	struct wlr_session_lock_surface_v1 *lock_surface;
	struct wlr_scene_buffer *lockbuffer; /* oranger's own lock screen */
	int lockdrawn; /* a frame has gone out since the session locked */
	struct wlr_box geometry; /* monitor area, layout-relative */
	struct wlr_box windowarea; /* window area, layout-relative */
	struct wlr_box tabrow; /* layout-relative, the cell row above windowarea */
	struct wlr_scene_buffer *tabrowbuffer;
	uint64_t tabrowhash; /* of all the row was drawn from; 0 to draw it again */
	Tray trays[2]; /* TrayLeft, TrayRight */
	Wallpaper wallpaper;
	Font font; /* the tab row's, at this monitor's scale */
	int fontloaded;
	Glyph glyphs[256]; /* the font's, each at its codepoint's remainder */
	struct wl_list layers[4]; /* LayerSurface.link */
	uint32_t tag; /* the tag it shows, one bit */
	uint32_t assignedtags; /* its form's :tags */
	int showsall; /* every tag that lives here, mod+0 */
	int dim; /* percent; 100 is none */
	struct wlr_color_transform *color; /* night light and dim; none while neither is on */
	int coloruntested; /* the output has not taken this color yet */
	int asleep;
	int hasmm; /* its form's :mm, over the size the monitor gives */
	int mm;
};

/* a (monitor ...) form, or the merge of every form matching one monitor */
typedef struct {
	const char *match;
	int haswildcard;
	int hasposition;
	int x, y;
	int hasscale;
	float scale;
	int hasmode;
	int width, height;
	int hasrefresh;
	int refresh; /* mHz */
	int hastransform;
	enum wl_output_transform transform;
	int hastags;
	uint32_t tags;
	int hasmm;
	int mm; /* the panel's width */
	int haswallpaper;
	const char *wallpaper; /* a (wallpaper :name ...) */
} MonitorForm;

typedef struct {
	struct wlr_pointer_constraint_v1 *constraint;
	struct wl_listener destroy;
} PointerConstraint;

typedef struct {
	const char *id;
	const char *title;
	uint32_t tags;
} Rule;

typedef struct {
	struct wlr_scene_tree *scene;

	struct wlr_session_lock_v1 *lock;
	struct wl_listener new_surface;
	struct wl_listener unlock;
	struct wl_listener destroy;
} SessionLock;

/* color.c */
extern int nightlight;
void brightnessset(const Arg *argument);
void brightnessstep(const Arg *argument);
void recolor(Monitor *monitor);
void recolorall(void);
struct wlr_color_transform *rendercolor(Monitor *monitor);
void setdim(Monitor *monitor, int percent);
void setgamma(Monitor *monitor, struct wlr_output_state *state);
void setnightlight(const Arg *argument);
int switched(int state, const Arg *argument);
void stepdim(Monitor *monitor, int by);

/* config.c */
extern const Choice traysides[];
extern const Choice switches[];
const Choice *findchoice(const Choice *choices, const char *name);
extern int followsmouse;
extern int idlewhenhidden;
extern unsigned int borderpixels;
extern uint32_t scheme[16]; /* RGBA, base00 to base0F */
extern FontSource fontsource; /* :font, else sc2's built-in Go Mono */
extern uint32_t cellheight; /* logical pixels; sc2's font size */
extern SideForm sideforms[2];
extern double windowaspect; /* (windows :aspect), width over height */
extern int leastsidecells; /* (windows :least-side) */
extern int traytoggle;
extern double trayfriction; /* the share of an item's speed lost each step */
extern int trayclick; /* ClickOpen, ClickRequest or both */
extern float trayopacity;
extern int nightlighttemperature; /* kelvin */
extern float rootcolor[4];
extern float bordercolor[4];
extern float focuscolor[4];
extern float urgentcolor[4];
extern Rule *rules;
extern size_t rulecount;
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
extern Key *keys;
extern size_t keycount;
extern Button *buttons;
extern size_t buttoncount;
void setcolor(float color[static 4], uint32_t rgba);
int appborder(const char *appid);
float appopacity(const char *appid);
int monitorform(struct wlr_output *output, MonitorForm *form);
int monitorwallpaper(struct wlr_output *output, WallpaperForm *form);
void listmonitors(void);
void readconfig(void);
void reload(const Arg *argument);
void watchconfig(void);
void closeconfig(void);

/* client.c */
void colorborder(struct wlr_scene_rect *border[static 4], const float color[static 4]);
void createborder(struct wlr_scene_rect *border[static 4], struct wlr_scene_tree *parent, void *owner,
		const float color[static 4]);
void createdecoration(struct wl_listener *listener, void *data);
void createnotify(struct wl_listener *listener, void *data);
void createpopup(struct wl_listener *listener, void *data);
void focusclient(Client *client);
Client *focustop(Monitor *monitor);
void killclient(const Arg *argument);
void placeborder(struct wlr_scene_rect *border[static 4], struct wlr_box box, int width);
void resize(Client *client, struct wlr_box geometry);
Client *rootof(Client *client);
void setfullscreen(Client *client, int fullscreen);
void setopacity(Client *client);
void setmon(Client *client, Monitor *monitor, uint32_t tag);
void urgent(struct wl_listener *listener, void *data);
#ifdef XWAYLAND
void createnotifyx11(struct wl_listener *listener, void *data);
void xwaylandready(struct wl_listener *listener, void *data);
#endif

/* input.c */
extern int stayawake;
void axisnotify(struct wl_listener *listener, void *data);
void buttonpress(struct wl_listener *listener, void *data);
void checkidleinhibitor(struct wlr_surface *exclude);
void createidleinhibitor(struct wl_listener *listener, void *data);
KeyboardGroup *createkeyboardgroup(void);
void configureinput(void);
void setstayawake(const Arg *argument);
void createpointerconstraint(struct wl_listener *listener, void *data);
void cursorframe(struct wl_listener *listener, void *data);
void destroykeyboardgroup(struct wl_listener *listener, void *data);
void inputdevice(struct wl_listener *listener, void *data);
void motionabsolute(struct wl_listener *listener, void *data);
void motionnotify(uint32_t time, struct wlr_input_device *device, double surfacex,
		double surfacey, double sx_unaccel, double sy_unaccel);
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

/* layer.c */
void arrangelayers(Monitor *monitor);
void createlayersurface(struct wl_listener *listener, void *data);
void focuslayer(LayerSurface *layer);
void keyboardfocusnotify(struct wl_listener *listener, void *data);
void matchborders(void);
void placesideapp(LayerSurface *layer, struct wlr_box box, int shown);
void unfocuslayer(void);

/* layout.c */
void arrange(Monitor *monitor);
void focustab(const Arg *argument);
int istab(Client *client, Monitor *monitor);
void movetab(const Arg *argument);
void selecttab(Client *tab);
void shifttab(const Arg *argument);
void showtab(const Arg *argument);
void togglefullscreen(const Arg *argument);

/* install.c */
int install(void);
int uninstall(void);

/* lock.c */
extern int lockshown; /* locked, and no monitor shows the session any more */
void destroylocksurface(struct wl_listener *listener, void *data);
void drawlock(Monitor *monitor);
void drawlocks(void);
void lockframe(Monitor *monitor);
int lockkey(uint32_t character);
void locksettled(void);
void lockscreen(const Arg *argument);
void locksession(struct wl_listener *listener, void *data);
int waslocked(void);

/* main.c */
extern int locked;
extern void *exclusive_focus;
extern struct wl_display *display;
extern struct wl_event_loop *event_loop;
extern struct wlr_scene *scene;
extern struct wlr_scene_tree *layers[NUM_LAYERS];
extern struct wlr_scene_tree *wallpapers; /* under layers[LyrBg] */
extern struct wlr_scene_tree *drag_icon;
extern struct wlr_renderer *renderer;
extern struct wlr_allocator *allocator;
extern struct wlr_session *session;
extern struct wl_list clients; /* tab order */
extern struct wl_list focusorder;  /* focus order */
extern struct wlr_idle_notifier_v1 *idle_notifier;
extern struct wlr_idle_inhibit_manager_v1 *idle_inhibit_manager;
extern struct wlr_output_manager_v1 *output_manager;
extern struct wlr_gamma_control_manager_v1 *gamma_control_manager;
extern struct wlr_pointer_constraints_v1 *pointer_constraints;
extern struct wlr_relative_pointer_manager_v1 *relative_pointer_manager;
extern struct wlr_cursor *cursor;
extern struct wlr_xcursor_manager *cursor_manager;
extern struct wlr_scene_rect *root_background;
extern struct wlr_scene_rect *locked_background;
extern struct wlr_seat *seat;
extern KeyboardGroup *keyboard_group;
extern unsigned int cursor_mode;
extern Client *grabclient;
extern struct wlr_output_layout *output_layout;
extern struct wlr_box screengeometry;
extern struct wl_list monitors;
extern Monitor *selectedmonitor;
extern struct wl_listener request_activate;
#ifdef XWAYLAND
extern struct wlr_xwayland *xwayland;
#endif
void printstatus(void);

/* output.c */
void configuremonitors(void);
void createmon(struct wl_listener *listener, void *data);
Monitor *dirtomon(enum wlr_direction direction);
void outputmgrapply(struct wl_listener *listener, void *data);
void ordertags(void);
void outputmgrtest(struct wl_listener *listener, void *data);
void powermgrsetmode(struct wl_listener *listener, void *data);
void updatemons(struct wl_listener *listener, void *data);
Monitor *xytomon(double layoutx, double layouty);

/* report.c */
struct kipp_record;
void report(void);
void reportclose(void);
void reportevent(struct kipp_record *record);
void reportopen(void);
int requestlock(void);
void reporttrayopen(const char *uri, int side);

/* draw.c */
typedef struct {
	struct wlr_buffer base;
	uint32_t *pixels; /* ARGB8888 */
	int width, height;
} PixelBuffer;
const raster_image *appicon(const char *appid, int32_t size);
const raster_image *pathicon(const char *path, int32_t size);
const raster_image *namedicon(const char *name, int32_t size);
void seticontheme(const char *name);
void forgeticons(void);
void forgetdrawn(void);
void loadfont(Monitor *monitor);
void closefont(Monitor *monitor);
int scaled(int length, float scale);
PixelBuffer *createpixels(struct wlr_box box, float scale);
uint32_t premultiplied(uint32_t rgba);
PixelBuffer *imagepixels(const raster_image *image);
void showpixels(struct wlr_scene_buffer *node, PixelBuffer *buffer, struct wlr_box box);
Pane createpane(struct wlr_scene_tree *parent);
void clearpane(Pane *pane);
void showpanecolor(Pane *pane, struct wlr_box box, uint32_t rgba, float opacity);
void showpanepixels(Pane *pane, PixelBuffer *buffer, struct wlr_box box);
void fill(PixelBuffer *buffer, struct wlr_box box, uint32_t rgba);
void fillbox(PixelBuffer *buffer, struct wlr_box box, shapes_box look);
void drawimage(PixelBuffer *buffer, const raster_image *image, int left, int top);
int labellength(const char *label);
void drawlabel(PixelBuffer *buffer, Monitor *monitor, const char *label, int left, int top, int columns, uint32_t rgba);

/* drop.c */
int dragitemout(int side, const char *uri, uint32_t action, PixelBuffer *picture, float scale);
int droponto(Monitor *monitor, int side, double x, double y);

/* items.c */
void additem(int side, const char *uri, double x, double y);
void itemschanged(void);
int hasitems(int side);
void closeitems(void);
void drawitems(Monitor *monitor, int side, PixelBuffer *buffer);
void fileuri(char uri[URIMAX], const char *path);
int moveitem(double x, double y);
void openitems(void);
int pressitem(Monitor *monitor, int side, double x, double y, uint32_t button);
void pushitems(void);
void releaseitem(void);
void removelink(int side, const char *uri);
void removeuri(int side, const char *uri);
int rightpressitem(Monitor *monitor, int side, double x, double y, uint32_t time);

/* tray.c */
void drawtrays(Monitor *monitor);
void staletray(int side);
void placetrays(Monitor *monitor, struct wlr_box *area, LayerSurface *const apps[2]);
int trayat(Monitor *monitor, double x, double y, int *side);
void toggletray(const Arg *argument);

/* wallpaper.c */
int slideshow(const WallpaperForm *form);
void createwallpaper(Monitor *monitor);
void destroywallpaper(Monitor *monitor);
void placewallpaper(Monitor *monitor);

/* worker.c */
void queuejob(Job *job);
int canceljob(Job *job);
void startworker(void);
void stopworker(void);

/* tabrow.c */
void drawtabrow(Monitor *monitor);
void drawtabrows(void);
Client *tabunder(Monitor *monitor, double x);

/* step.c */
void chvt(const Arg *argument);
void focusmon(const Arg *argument);
void quit(const Arg *argument);
void spawn(const Arg *argument);
void tag(const Arg *argument);
Monitor *taghome(uint32_t tag);
void tagmon(const Arg *argument);
void view(const Arg *argument);
void viewall(const Arg *argument);
void viewprevious(const Arg *argument);
uint32_t visibletags(Monitor *monitor);

#include "client.h"
