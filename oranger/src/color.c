/* See LICENSE file for copyright and license details. */
#include "kipp.h"
#include "oranger.h"

#define TABLESIZE 256
#define DIMFLOOR 10 /* percent; a dimmed screen stays readable */

static double channel(double value);
static void recolor(Monitor *monitor);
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
	struct wlr_color_transform *stages[2];
	uint16_t tables[3][TABLESIZE];
	double shares[3] = {1, 1, 1};
	int channelindex, index;

	wlr_color_transform_unref(monitor->color);
	monitor->color = NULL;
	if (nightlight)
		whitepoint(nightlighttemperature, &shares[0], &shares[1], &shares[2]);
	if (nightlight || monitor->dim < 100) {
		for (channelindex = 0; channelindex < 3; channelindex++) {
			for (index = 0; index < TABLESIZE; index++)
				tables[channelindex][index] = (uint16_t)(65535.0 * index / (TABLESIZE - 1)
						* shares[channelindex] * monitor->dim / 100);
		}
		stages[0] = wlr_color_transform_init_linear_to_inverse_eotf(WLR_COLOR_TRANSFER_FUNCTION_GAMMA22);
		stages[1] = wlr_color_transform_init_lut_3x1d(TABLESIZE, tables[0], tables[1], tables[2]);
		if (stages[0] && stages[1])
			monitor->color = wlr_color_transform_init_pipeline(stages, 2);
		wlr_color_transform_unref(stages[0]);
		wlr_color_transform_unref(stages[1]);
	}
	wlr_output_update_needs_frame(monitor->wlr_output);
	printstatus();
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

/* (:brightness +5) or (:brightness 40), on the focused monitor: kippsrv's brightness source answers. */
void
brightnessset(const Arg *argument)
{
	struct kipp_record record;

	if (!selectedmonitor)
		return;
	kipp_begin(&record, "publish", "brightness/request");
	kipp_add(&record, "monitor", "%s", selectedmonitor->wlr_output->name);
	kipp_add(&record, "action", "set");
	kipp_add(&record, "percent", "%d", argument->integer);
	reportevent(&record);
}

void
brightnessstep(const Arg *argument)
{
	struct kipp_record record;

	if (!selectedmonitor)
		return;
	kipp_begin(&record, "publish", "brightness/request");
	kipp_add(&record, "monitor", "%s", selectedmonitor->wlr_output->name);
	kipp_add(&record, "action", "step");
	kipp_add(&record, "by", "%d", argument->integer);
	reportevent(&record);
}

/* The color table for a frame: none while a client holds the monitor's gamma, as that one wins. */
struct wlr_color_transform *
monitorcolor(Monitor *monitor)
{
	if (wlr_gamma_control_manager_v1_get_control(gamma_control_manager, monitor->wlr_output))
		return NULL;
	return monitor->color;
}

void
recolorall(void)
{
	Monitor *monitor;
	wl_list_for_each(monitor, &monitors, link)
		recolor(monitor);
}

void
setdim(Monitor *monitor, int percent)
{
	monitor->dim = MIN(100, MAX(DIMFLOOR, percent));
	recolor(monitor);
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
	nightlight = argument->unsignedinteger == NightlightToggle ? !nightlight
			: argument->unsignedinteger == NightlightOn;
	recolorall();
}
