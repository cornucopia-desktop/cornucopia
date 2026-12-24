/* See LICENSE file for copyright and license details. */
#include "kipp.h"
#include "oranger.h"

#define RENDERTABLE 256 /* the table's size where the renderer applies it */
#define DIMFLOOR 10 /* percent; a dimmed screen stays readable */

static void brightnessrequest(const char *action, const char *key, int value);
static double channel(double value);
static void whitepoint(int temperature, double *red, double *green, double *blue);

int nightlight;

/* 0 to 255, as a share of 1 */
double
channel(double value)
{
	return MIN(255, MAX(0, value)) / 255;
}

/* Night light's warmth times the dim, after sRGB's encoding: none when neither is on. */
void
recolor(Monitor *monitor)
{
	struct wlr_color_transform *encoding, *table;
	size_t gammasize = wlr_output_get_gamma_size(monitor->wlr_output);
	size_t index, size = gammasize ? gammasize : RENDERTABLE;
	uint16_t *tables;
	double shares[3] = {1, 1, 1};
	int channelindex;

	wlr_color_transform_unref(monitor->color);
	monitor->color = NULL;
	monitor->coloruntested = 1;
	if (nightlight)
		whitepoint(nightlighttemperature, &shares[0], &shares[1], &shares[2]);
	if (nightlight || monitor->dim < 100) {
		tables = ecalloc(3 * size, sizeof(*tables));
		for (channelindex = 0; channelindex < 3; channelindex++) {
			for (index = 0; index < size; index++)
				tables[channelindex * size + index] = (uint16_t)(65535.0 * index / (size - 1)
						* shares[channelindex] * monitor->dim / 100);
		}
		table = wlr_color_transform_init_lut_3x1d(size, tables, tables + size, tables + 2 * size);
		free(tables);
		if (gammasize) {
			monitor->color = table;
		} else {
			encoding = wlr_color_transform_init_linear_to_inverse_eotf(WLR_COLOR_TRANSFER_FUNCTION_GAMMA22);
			if (encoding && table)
				monitor->color = wlr_color_transform_init_pipeline(
						(struct wlr_color_transform *[]){encoding, table}, 2);
			wlr_color_transform_unref(encoding);
			wlr_color_transform_unref(table);
		}
	}
	wlr_output_update_needs_frame(monitor->wlr_output);
}

/* A blackbody's color at temperature kelvin, by Tanner Helland's fit: white at 6600. */
void
whitepoint(int temperature, double *red, double *green, double *blue)
{
	double hundreds = temperature / 100.0;

	*red = hundreds <= 66 ? 1 : channel(329.698727446 * pow(hundreds - 60, -0.1332047592));
	*green = hundreds <= 66 ? channel(99.4708025861 * log(hundreds) - 161.1195681661)
			: channel(288.1221695283 * pow(hundreds - 60, -0.0755148492));
	*blue = hundreds >= 66 ? 1 : hundreds <= 19 ? 0 : channel(138.5177312231 * log(hundreds - 10) - 305.0447927307);
}

/* A request for the focused monitor: kippsrv's brightness source answers. */
void
brightnessrequest(const char *action, const char *key, int value)
{
	struct kipp_record record;

	if (!selectedmonitor)
		return;
	kipp_begin(&record, "publish", "brightness/request");
	kipp_add(&record, "monitor", "%s", selectedmonitor->wlr_output->name);
	kipp_add(&record, "action", "%s", action);
	kipp_add(&record, key, "%d", value);
	reportevent(&record);
}

/* (:brightness 40) */
void
brightnessset(const Arg *argument)
{
	brightnessrequest("set", "percent", argument->integer);
}

/* (:brightness +5) */
void
brightnessstep(const Arg *argument)
{
	brightnessrequest("step", "by", argument->integer);
}

/* The color for the renderer to apply, on an output with no gamma table. Only wlroots' Vulkan
 * renderer does. None while a client holds the monitor's gamma, as that one wins. */
struct wlr_color_transform *
rendercolor(Monitor *monitor)
{
	if (wlr_output_get_gamma_size(monitor->wlr_output)
			|| wlr_gamma_control_manager_v1_get_control(gamma_control_manager, monitor->wlr_output))
		return NULL;
	return monitor->color;
}

/* The color into a frame's state, for the output's gamma table. One the output refuses is dropped,
 * so the frame still shows. */
void
setgamma(Monitor *monitor, struct wlr_output_state *state)
{
	if (!wlr_output_get_gamma_size(monitor->wlr_output)
			|| wlr_gamma_control_manager_v1_get_control(gamma_control_manager, monitor->wlr_output))
		return;
	wlr_output_state_set_color_transform(state, monitor->color);
	if (monitor->coloruntested && monitor->color && !wlr_output_test_state(monitor->wlr_output, state)) {
		fprintf(stderr, "oranger: %s refuses night light and dim\n", monitor->wlr_output->name);
		wlr_color_transform_unref(monitor->color);
		monitor->color = NULL;
		wlr_output_state_set_color_transform(state, NULL);
	}
	monitor->coloruntested = 0;
}

void
recolorall(void)
{
	Monitor *monitor;
	wl_list_for_each(monitor, &monitors, link)
		recolor(monitor);
	printstatus();
}

void
setdim(Monitor *monitor, int percent)
{
	monitor->dim = MIN(100, MAX(DIMFLOOR, percent));
	recolor(monitor);
	printstatus();
}

void
stepdim(Monitor *monitor, int by)
{
	setdim(monitor, monitor->dim + by);
}

/* (:nightlight on|off|toggle) */
void
setnightlight(const Arg *argument)
{
	nightlight = switched(nightlight, argument);
	recolorall();
}

/* the state after on, off or toggle */
int
switched(int state, const Arg *argument)
{
	return argument->unsignedinteger == SwitchToggle ? !state : argument->unsignedinteger == SwitchOn;
}
