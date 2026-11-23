/* See LICENSE file for copyright and license details. */
#include <getopt.h>
#include <signal.h>
#include <unistd.h>
#include <wlr/backend.h>
#include <wlr/render/allocator.h>
#include <wlr/render/wlr_renderer.h>
#include <wlr/types/wlr_alpha_modifier_v1.h>
#include <wlr/types/wlr_cursor_shape_v1.h>
#include <wlr/types/wlr_data_control_v1.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_drm.h>
#include <wlr/types/wlr_export_dmabuf_v1.h>
#include <wlr/types/wlr_ext_image_capture_source_v1.h>
#include <wlr/types/wlr_ext_image_copy_capture_v1.h>
#include <wlr/types/wlr_gamma_control_v1.h>
#include <wlr/types/wlr_idle_inhibit_v1.h>
#include <wlr/types/wlr_idle_notify_v1.h>
#include <wlr/types/wlr_linux_dmabuf_v1.h>
#include <wlr/types/wlr_linux_drm_syncobj_v1.h>
#include <wlr/types/wlr_output_management_v1.h>
#include <wlr/types/wlr_output_power_management_v1.h>
#include <wlr/types/wlr_pointer_constraints_v1.h>
#include <wlr/types/wlr_presentation_time.h>
#include <wlr/types/wlr_primary_selection.h>
#include <wlr/types/wlr_primary_selection_v1.h>
#include <wlr/types/wlr_relative_pointer_v1.h>
#include <wlr/types/wlr_screencopy_v1.h>
#include <wlr/types/wlr_server_decoration.h>
#include <wlr/types/wlr_single_pixel_buffer_v1.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_virtual_keyboard_v1.h>
#include <wlr/types/wlr_virtual_pointer_v1.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_xdg_activation_v1.h>
#include <wlr/types/wlr_xdg_decoration_v1.h>
#include <wlr/types/wlr_xdg_output_v1.h>
#include <wlr/util/log.h>

#include "oranger.h"
#include "client.h"

struct wl_display *display;
struct wl_event_loop *event_loop;
struct wlr_scene *scene;
struct wlr_scene_tree *layers[NUM_LAYERS];
struct wlr_scene_tree *drag_icon;
struct wlr_ext_foreign_toplevel_list_v1 *foreign_list;
struct wlr_renderer *renderer;
struct wlr_allocator *allocator;
struct wlr_session *session;
struct wl_list clients; /* tiling order */
struct wl_list focusorder;  /* focus order */
struct wlr_idle_notifier_v1 *idle_notifier;
struct wlr_idle_inhibit_manager_v1 *idle_inhibit_manager;
struct wlr_output_manager_v1 *output_manager;
struct wlr_pointer_constraints_v1 *pointer_constraints;
struct wlr_relative_pointer_manager_v1 *relative_pointer_manager;
struct wlr_cursor *cursor;
struct wlr_xcursor_manager *cursor_manager;
struct wlr_scene_rect *root_background;
struct wlr_scene_rect *locked_background;
struct wlr_seat *seat;
KeyboardGroup *keyboard_group;
struct wlr_output_layout *output_layout;
struct wlr_box screengeometry;
struct wl_list monitors;
Monitor *selectedmonitor;
#ifdef XWAYLAND
struct wlr_xwayland *xwayland;
#endif

static pid_t child_process = -1;
static struct wlr_backend *backend;
static struct wlr_compositor *compositor;
static struct wlr_ext_foreign_toplevel_image_capture_source_manager_v1
		*capture_manager;
static struct wlr_gamma_control_manager_v1 *gamma_manager;
static struct wlr_xdg_shell *xdg_shell;
static struct wlr_xdg_activation_v1 *activation;
static struct wlr_xdg_decoration_manager_v1 *xdg_decoration_manager;
static struct wlr_layer_shell_v1 *layer_shell;
static struct wlr_virtual_keyboard_manager_v1 *virtual_keyboard_manager;
static struct wlr_virtual_pointer_manager_v1 *virtual_pointer_manager;
static struct wlr_cursor_shape_manager_v1 *cursor_shape_manager;
static struct wlr_output_power_manager_v1 *power_manager;
static struct wlr_session_lock_manager_v1 *session_lock_manager;

static void cleanuplisteners(void);
static void gpureset(struct wl_listener *listener, void *data);

/* global event handlers */
static struct wl_listener cursor_axis = {.notify = axisnotify};
/* named, not LISTEN_STATIC: wlroots asserts this signal has no listeners
 * left when the display is destroyed. */
static struct wl_listener capture_request = {.notify = capturerequest};
static struct wl_listener cursor_button = {.notify = buttonpress};
static struct wl_listener cursor_frame = {.notify = cursorframe};
static struct wl_listener cursor_motion = {.notify = motionrelative};
static struct wl_listener cursor_motion_absolute = {.notify = motionabsolute};
static struct wl_listener gpu_reset = {.notify = gpureset};
static struct wl_listener layout_change = {.notify = updatemons};
static struct wl_listener new_idle_inhibitor = {.notify = createidleinhibitor};
static struct wl_listener new_input_device = {.notify = inputdevice};
static struct wl_listener new_virtual_keyboard = {.notify = virtualkeyboard};
static struct wl_listener new_virtual_pointer = {.notify = virtualpointer};
static struct wl_listener new_pointer_constraint = {.notify = createpointerconstraint};
static struct wl_listener new_output = {.notify = createmon};
static struct wl_listener new_xdg_toplevel = {.notify = createnotify};
static struct wl_listener new_xdg_popup = {.notify = createpopup};
static struct wl_listener new_xdg_decoration = {.notify = createdecoration};
static struct wl_listener new_layer_surface = {.notify = createlayersurface};
static struct wl_listener output_manager_apply = {.notify = outputmgrapply};
static struct wl_listener output_manager_test = {.notify = outputmgrtest};
static struct wl_listener output_power_manager_set_mode = {.notify = powermgrsetmode};
static struct wl_listener request_activate = {.notify = urgent};
static struct wl_listener request_cursor = {.notify = setcursor};
static struct wl_listener request_set_primary_selection = {.notify = setpsel};
static struct wl_listener request_set_selection = {.notify = setsel};
static struct wl_listener request_set_cursor_shape = {.notify = setcursorshape};
static struct wl_listener request_start_drag = {.notify = requeststartdrag};
static struct wl_listener start_drag = {.notify = startdrag};
static struct wl_listener new_session_lock = {.notify = locksession};
#ifdef XWAYLAND
static struct wl_listener new_xwayland_surface = {.notify = createnotifyx11};
static struct wl_listener xwayland_ready = {.notify = xwaylandready};
#endif

static void
cleanup(void)
{
	cleanuplisteners();
#ifdef XWAYLAND
	wlr_xwayland_destroy(xwayland);
	xwayland = NULL;
#endif
	wl_display_destroy_clients(display);
	if (child_process > 0) {
		kill(-child_process, SIGTERM);
		waitpid(child_process, NULL, 0);
	}
	wlr_xcursor_manager_destroy(cursor_manager);

	destroykeyboardgroup(&keyboard_group->destroy, NULL);

	/* If it's not destroyed manually, it will cause a use-after-free of wlr_seat.
	 * Destroy it until it's fixed on the wlroots side */
	wlr_backend_destroy(backend);

	wl_display_destroy(display);
	/* Destroy after the wayland display (when the monitors are already destroyed)
	   to avoid destroying them with an invalid scene output. */
	wlr_scene_node_destroy(&scene->tree.node);
	scriptcleanup();
}

static void
cleanuplisteners(void)
{
	wl_list_remove(&capture_request.link);
	wl_list_remove(&cursor_axis.link);
	wl_list_remove(&cursor_button.link);
	wl_list_remove(&cursor_frame.link);
	wl_list_remove(&cursor_motion.link);
	wl_list_remove(&cursor_motion_absolute.link);
	wl_list_remove(&gpu_reset.link);
	wl_list_remove(&new_idle_inhibitor.link);
	wl_list_remove(&layout_change.link);
	wl_list_remove(&new_input_device.link);
	wl_list_remove(&new_virtual_keyboard.link);
	wl_list_remove(&new_virtual_pointer.link);
	wl_list_remove(&new_pointer_constraint.link);
	wl_list_remove(&new_output.link);
	wl_list_remove(&new_xdg_toplevel.link);
	wl_list_remove(&new_xdg_decoration.link);
	wl_list_remove(&new_xdg_popup.link);
	wl_list_remove(&new_layer_surface.link);
	wl_list_remove(&output_manager_apply.link);
	wl_list_remove(&output_manager_test.link);
	wl_list_remove(&output_power_manager_set_mode.link);
	wl_list_remove(&request_activate.link);
	wl_list_remove(&request_cursor.link);
	wl_list_remove(&request_set_primary_selection.link);
	wl_list_remove(&request_set_selection.link);
	wl_list_remove(&request_set_cursor_shape.link);
	wl_list_remove(&request_start_drag.link);
	wl_list_remove(&start_drag.link);
	wl_list_remove(&new_session_lock.link);
#ifdef XWAYLAND
	/* only added if the server was created */
	if (xwayland) {
		wl_list_remove(&new_xwayland_surface.link);
		wl_list_remove(&xwayland_ready.link);
	}
#endif
}

static void
gpureset(struct wl_listener *listener, void *data)
{
	struct wlr_renderer *old_renderer = renderer;
	struct wlr_allocator *old_allocator = allocator;
	struct Monitor *monitor;
	if (!(renderer = wlr_renderer_autocreate(backend)))
		die("couldn't recreate renderer");

	if (!(allocator = wlr_allocator_autocreate(backend, renderer)))
		die("couldn't recreate allocator");

	wl_list_remove(&gpu_reset.link);
	wl_signal_add(&renderer->events.lost, &gpu_reset);

	wlr_compositor_set_renderer(compositor, renderer);

	wl_list_for_each(monitor, &monitors, link) {
		wlr_output_init_render(monitor->wlr_output, allocator, renderer);
	}

	wlr_allocator_destroy(old_allocator);
	wlr_renderer_destroy(old_renderer);
}

static void
handlesig(int signalnumber)
{
	if (signalnumber == SIGCHLD)
		while (waitpid(-1, NULL, WNOHANG) > 0);
	else if (signalnumber == SIGINT || signalnumber == SIGTERM)
		quit(NULL);
}

void
monitortags(Monitor *monitor, uint32_t *occupied, uint32_t *urgent)
{
	Client *client;

	*occupied = *urgent = 0;
	wl_list_for_each(client, &clients, link) {
		if (client->monitor != monitor)
			continue;
		*occupied |= client->tags;
		if (client->isurgent)
			*urgent |= client->tags;
	}
}

void
printstatus(void)
{
	Monitor *monitor = NULL;
	Client *client;
	uint32_t occupiedtags, urgenttags, selectedtags;

	wl_list_for_each(monitor, &monitors, link) {
		monitortags(monitor, &occupiedtags, &urgenttags);
		if ((client = focustop(monitor))) {
			printf("%s title %s\n", monitor->wlr_output->name, client_get_title(client));
			printf("%s appid %s\n", monitor->wlr_output->name, client_get_appid(client));
			printf("%s fullscreen %d\n", monitor->wlr_output->name, client->isfullscreen);
			printf("%s floating %d\n", monitor->wlr_output->name, client->isfloating);
			selectedtags = client->tags;
		} else {
			printf("%s title \n", monitor->wlr_output->name);
			printf("%s appid \n", monitor->wlr_output->name);
			printf("%s fullscreen \n", monitor->wlr_output->name);
			printf("%s floating \n", monitor->wlr_output->name);
			selectedtags = 0;
		}

		printf("%s selmon %u\n", monitor->wlr_output->name, monitor == selectedmonitor);
		printf("%s tags %"PRIu32" %"PRIu32" %"PRIu32" %"PRIu32"\n",
			monitor->wlr_output->name, occupiedtags, monitor->tagset[monitor->selectedtags], selectedtags, urgenttags);
		printf("%s layout %s\n", monitor->wlr_output->name, monitor->layoutsymbol);
	}
	fflush(stdout);
	reportstatus();
}

static void
run(char *startup_command)
{
	/* Add a Unix socket to the Wayland display. */
	const char *socket = wl_display_add_socket_auto(display);
	if (!socket)
		die("startup: display_add_socket_auto");
	setenv("WAYLAND_DISPLAY", socket, 1);

	/* Start the backend. This will enumerate outputs and inputs, become the DRM
	 * master, etc */
	if (!wlr_backend_start(backend))
		die("startup: backend_start");
	reportstart();

	/* Now that the socket exists and the backend is started, run the startup command */
	if (startup_command) {
		int descriptors[2];
		if (pipe(descriptors) < 0)
			die("startup: pipe:");
		if ((child_process = fork()) < 0)
			die("startup: fork:");
		if (child_process == 0) {
			setsid();
			dup2(descriptors[0], STDIN_FILENO);
			close(descriptors[0]);
			close(descriptors[1]);
			execl("/bin/sh", "/bin/sh", "-c", startup_command, NULL);
			die("startup: execl:");
		}
		dup2(descriptors[1], STDOUT_FILENO);
		close(descriptors[1]);
		close(descriptors[0]);
	}

	/* Mark stdout as non-blocking to avoid the startup script
	 * causing dwl to freeze when a user neither closes stdin
	 * nor consumes standard input in his startup script */

	if (fd_set_nonblock(STDOUT_FILENO) < 0)
		close(STDOUT_FILENO);

	printstatus();

	/* At this point the outputs are initialized, choose initial selectedmonitor based on
	 * cursor position, and set default cursor image */
	selectedmonitor = xytomon(cursor->x, cursor->y);

	/* TODO hack to get cursor to display in its initial location (100, 100)
	 * instead of (0, 0) and then jumping. Still may not be fully
	 * initialized, as the image/coordinates are not transformed for the
	 * monitor when displayed here */
	wlr_cursor_warp_closest(cursor, NULL, cursor->x, cursor->y);
	wlr_cursor_set_xcursor(cursor, cursor_manager, "default");

	/* Run the Wayland event loop. This does not return until you exit the
	 * compositor. Starting the backend rigged up all of the necessary event
	 * loop configuration to listen to libinput events, DRM events, generate
	 * frame events at the refresh rate, and so on. */
	wl_display_run(display);
}

static void
setup(void)
{
	int drm_descriptor, index, signals[] = {SIGCHLD, SIGINT, SIGTERM, SIGPIPE};
	struct sigaction signalaction = {.sa_flags = SA_RESTART, .sa_handler = handlesig};
	sigemptyset(&signalaction.sa_mask);

	for (index = 0; index < (int)LENGTH(signals); index++)
		sigaction(signals[index], &signalaction, NULL);

	wlr_log_init(log_level, NULL);

	/* The Wayland display is managed by libwayland. It handles accepting
	 * clients from the Unix socket, manging Wayland globals, and so on. */
	display = wl_display_create();
	event_loop = wl_display_get_event_loop(display);

	/* The backend is a wlroots feature which abstracts the underlying input and
	 * output hardware. The autocreate option will choose the most suitable
	 * backend based on the current environment, such as opening an X11 window
	 * if an X11 server is running. */
	if (!(backend = wlr_backend_autocreate(event_loop, &session)))
		die("couldn't create backend");

	/* Initialize the scene graph used to lay out windows */
	scene = wlr_scene_create();
	root_background = wlr_scene_rect_create(&scene->tree, 0, 0, rootcolor);
	for (index = 0; index < NUM_LAYERS; index++)
		layers[index] = wlr_scene_tree_create(&scene->tree);
	drag_icon = wlr_scene_tree_create(&scene->tree);
	wlr_scene_node_place_below(&drag_icon->node, &layers[LyrBlock]->node);

	/* Autocreates a renderer, either Pixman, GLES2 or Vulkan for us. The user
	 * can also specify a renderer using the WLR_RENDERER env var.
	 * The renderer is responsible for defining the various pixel formats it
	 * supports for shared memory, this configures that for clients. */
	if (!(renderer = wlr_renderer_autocreate(backend)))
		die("couldn't create renderer");
	wl_signal_add(&renderer->events.lost, &gpu_reset);

	/* Create shm, drm and linux_dmabuf interfaces by ourselves.
	 * The simplest way is to call:
	 *      wlr_renderer_init_wl_display(renderer);
	 * but we need to create the linux_dmabuf interface manually to integrate it
	 * with wlr_scene. */
	wlr_renderer_init_wl_shm(renderer, display);

	if (wlr_renderer_get_texture_formats(renderer, WLR_BUFFER_CAP_DMABUF)) {
		wlr_drm_create(display, renderer);
		wlr_scene_set_linux_dmabuf_v1(scene,
				wlr_linux_dmabuf_v1_create_with_renderer(display, 5, renderer));
	}

	if ((drm_descriptor = wlr_renderer_get_drm_fd(renderer)) >= 0 && renderer->features.timeline
			&& backend->features.timeline)
		wlr_linux_drm_syncobj_manager_v1_create(display, 1, drm_descriptor);

	/* Autocreates an allocator for us.
	 * The allocator is the bridge between the renderer and the backend. It
	 * handles the buffer creation, allowing wlroots to render onto the
	 * screen */
	if (!(allocator = wlr_allocator_autocreate(backend, renderer)))
		die("couldn't create allocator");

	/* This creates some hands-off wlroots interfaces. The compositor is
	 * necessary for clients to allocate surfaces and the data device manager
	 * handles the clipboard. Each of these wlroots interfaces has room for you
	 * to dig your fingers in and play with their behavior if you want. Note that
	 * the clients cannot set the selection directly without compositor approval,
	 * see the setsel() function. */
	compositor = wlr_compositor_create(display, 6, renderer);
	wlr_subcompositor_create(display);
	wlr_data_device_manager_create(display);
	wlr_export_dmabuf_manager_v1_create(display);
	wlr_screencopy_manager_v1_create(display);
	/* ext screen capture: a source per output, and one per window */
	wlr_ext_image_copy_capture_manager_v1_create(display, 1);
	wlr_ext_output_image_capture_source_manager_v1_create(display, 1);
	foreign_list = wlr_ext_foreign_toplevel_list_v1_create(display, 1);
	capture_manager = wlr_ext_foreign_toplevel_image_capture_source_manager_v1_create(display, 1);
	LISTEN(&capture_manager->events.new_request, &capture_request, capturerequest);
	wlr_data_control_manager_v1_create(display);
	wlr_primary_selection_v1_device_manager_create(display);
	wlr_viewporter_create(display);
	wlr_single_pixel_buffer_manager_v1_create(display);
	wlr_fractional_scale_manager_v1_create(display, 1);
	wlr_presentation_create(display, backend, 2);
	wlr_alpha_modifier_v1_create(display);

	/* Initializes the interface used to implement urgency hints */
	activation = wlr_xdg_activation_v1_create(display);
	wl_signal_add(&activation->events.request_activate, &request_activate);

	/* without a fallback size, gamma only works on a hardware LUT, which no
	 * VM has. 512 is sway's. */
	gamma_manager = wlr_gamma_control_manager_v1_create(display);
	gamma_manager->fallback_gamma_size = 512;
	wlr_scene_set_gamma_control_manager_v1(scene, gamma_manager);

	power_manager = wlr_output_power_manager_v1_create(display);
	wl_signal_add(&power_manager->events.set_mode, &output_power_manager_set_mode);

	/* Creates an output layout, which is a wlroots utility for working with an
	 * arrangement of screens in a physical layout. */
	output_layout = wlr_output_layout_create(display);
	wl_signal_add(&output_layout->events.change, &layout_change);

    wlr_xdg_output_manager_v1_create(display, output_layout);

	/* Configure a listener to be notified when new outputs are available on the
	 * backend. */
	wl_list_init(&monitors);
	wl_signal_add(&backend->events.new_output, &new_output);

	/* Set up our client lists, the xdg-shell and the layer-shell. The xdg-shell is a
	 * Wayland protocol which is used for application windows. For more
	 * detail on shells, refer to the article:
	 *
	 * https://drewdevault.com/2018/07/29/Wayland-shells.html
	 */
	wl_list_init(&clients);
	wl_list_init(&focusorder);

	xdg_shell = wlr_xdg_shell_create(display, 6);
	wl_signal_add(&xdg_shell->events.new_toplevel, &new_xdg_toplevel);
	wl_signal_add(&xdg_shell->events.new_popup, &new_xdg_popup);

	layer_shell = wlr_layer_shell_v1_create(display, 3);
	wl_signal_add(&layer_shell->events.new_surface, &new_layer_surface);

	idle_notifier = wlr_idle_notifier_v1_create(display);

	idle_inhibit_manager = wlr_idle_inhibit_v1_create(display);
	wl_signal_add(&idle_inhibit_manager->events.new_inhibitor, &new_idle_inhibitor);

	session_lock_manager = wlr_session_lock_manager_v1_create(display);
	wl_signal_add(&session_lock_manager->events.new_lock, &new_session_lock);
	locked_background = wlr_scene_rect_create(layers[LyrBlock], screengeometry.width, screengeometry.height,
			(float [4]){0.1f, 0.1f, 0.1f, 1.0f});
	wlr_scene_node_set_enabled(&locked_background->node, 0);

	/* Use decoration protocols to negotiate server-side decorations */
	wlr_server_decoration_manager_set_default_mode(
			wlr_server_decoration_manager_create(display),
			WLR_SERVER_DECORATION_MANAGER_MODE_SERVER);
	xdg_decoration_manager = wlr_xdg_decoration_manager_v1_create(display);
	wl_signal_add(&xdg_decoration_manager->events.new_toplevel_decoration, &new_xdg_decoration);

	pointer_constraints = wlr_pointer_constraints_v1_create(display);
	wl_signal_add(&pointer_constraints->events.new_constraint, &new_pointer_constraint);

	relative_pointer_manager = wlr_relative_pointer_manager_v1_create(display);

	/*
	 * Creates a cursor, which is a wlroots utility for tracking the cursor
	 * image shown on screen.
	 */
	cursor = wlr_cursor_create();
	wlr_cursor_attach_output_layout(cursor, output_layout);

	/* Creates an xcursor manager, another wlroots utility which loads up
	 * Xcursor themes to source cursor images from and makes sure that cursor
	 * images are available at all scale factors on the screen (necessary for
	 * HiDPI support). Scaled cursors will be loaded with each output. */
	cursor_manager = wlr_xcursor_manager_create(NULL, 24);
	setenv("XCURSOR_SIZE", "24", 1);

	/*
	 * wlr_cursor *only* displays an image on screen. It does not move around
	 * when the pointer moves. However, we can attach input devices to it, and
	 * it will generate aggregate events for all of them. In these events, we
	 * can choose how we want to process them, forwarding them to clients and
	 * moving the cursor around. More detail on this process is described in
	 * https://drewdevault.com/2018/07/17/Input-handling-in-wlroots.html
	 *
	 * And more comments are sprinkled throughout the notify functions above.
	 */
	wl_signal_add(&cursor->events.motion, &cursor_motion);
	wl_signal_add(&cursor->events.motion_absolute, &cursor_motion_absolute);
	wl_signal_add(&cursor->events.button, &cursor_button);
	wl_signal_add(&cursor->events.axis, &cursor_axis);
	wl_signal_add(&cursor->events.frame, &cursor_frame);

	cursor_shape_manager = wlr_cursor_shape_manager_v1_create(display, 1);
	wl_signal_add(&cursor_shape_manager->events.request_set_shape, &request_set_cursor_shape);

	/*
	 * Configures a seat, which is a single "seat" at which a user sits and
	 * operates the computer. This conceptually includes up to one keyboard,
	 * pointer, touch, and drawing tablet device. We also rig up a listener to
	 * let us know when new input devices are available on the backend.
	 */
	wl_signal_add(&backend->events.new_input, &new_input_device);
	virtual_keyboard_manager = wlr_virtual_keyboard_manager_v1_create(display);
	wl_signal_add(&virtual_keyboard_manager->events.new_virtual_keyboard,
			&new_virtual_keyboard);
	virtual_pointer_manager = wlr_virtual_pointer_manager_v1_create(display);
    wl_signal_add(&virtual_pointer_manager->events.new_virtual_pointer,
            &new_virtual_pointer);

	seat = wlr_seat_create(display, "seat0");
	wl_signal_add(&seat->events.request_set_cursor, &request_cursor);
	wl_signal_add(&seat->events.request_set_selection, &request_set_selection);
	wl_signal_add(&seat->events.request_set_primary_selection, &request_set_primary_selection);
	wl_signal_add(&seat->events.request_start_drag, &request_start_drag);
	wl_signal_add(&seat->events.start_drag, &start_drag);

	keyboard_group = createkeyboardgroup();
	wl_list_init(&keyboard_group->destroy.link);

	output_manager = wlr_output_manager_v1_create(display);
	wl_signal_add(&output_manager->events.apply, &output_manager_apply);
	wl_signal_add(&output_manager->events.test, &output_manager_test);

	/* Make sure XWayland clients don't connect to the parent X server,
	 * e.g when running in the x11 backend or the wayland backend and the
	 * compositor has Xwayland support */
	unsetenv("DISPLAY");
#ifdef XWAYLAND
	/*
	 * Initialise the XWayland X server.
	 * It will be started when the first X client is started.
	 */
	if ((xwayland = wlr_xwayland_create(display, compositor, 1))) {
		wl_signal_add(&xwayland->events.ready, &xwayland_ready);
		wl_signal_add(&xwayland->events.new_surface, &new_xwayland_surface);

		setenv("DISPLAY", xwayland->display_name, 1);
	} else {
		fprintf(stderr, "failed to setup XWayland X server, continuing without it\n");
	}
#endif
	scriptsetup();
}

int
main(int argumentcount, char *arguments[])
{
	char *startup_command = NULL;
	int option;

	while ((option = getopt(argumentcount, arguments, "s:hdv")) != -1) {
		if (option == 's')
			startup_command = optarg;
		else if (option == 'd')
			log_level = WLR_DEBUG;
		else if (option == 'v')
			die("oranger " VERSION);
		else
			goto usage;
	}
	if (optind < argumentcount)
		goto usage;

	/* Wayland requires XDG_RUNTIME_DIR for creating its communications socket */
	if (!getenv("XDG_RUNTIME_DIR"))
		die("XDG_RUNTIME_DIR must be set");
	setup();
	run(startup_command);
	cleanup();
	return EXIT_SUCCESS;

usage:
	die("Usage: %s [-v] [-d] [-s startup command]", arguments[0]);
}
