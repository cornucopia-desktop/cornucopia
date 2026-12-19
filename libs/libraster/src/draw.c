// After flea's 3D preview (github.com/thisisgm/flea, ui_logic_model_preview: camera.rs, color.rs,
// raster.rs and scene.rs' decimate), Copyright (c) 2026 GM, under the MIT License in ../LICENSE-flea.
//
// An orthographic, depth-buffered fill of flat-shaded triangles, both sides, in 10% tone steps
// from ink's shade to ink. Y is up, as glTF has it, which polysmelt reads every format into.

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "common.h"

enum { STILL_SAMPLES = 2 };   // a side of a pixel, in a still
static const float FILL = 0.94f;           // the share of the view the bounding sphere takes at home
static const float SHADE_DROP = 0.30f;     // the shade is this much lower in OKLCH lightness
static const float LIGHT[3] = {-0.55f, 0.65f, 0.5f};  // right, up, toward the viewer: upper left

typedef struct {
    float right[3], up[3], toward[3];  // the view's axes; toward points at the viewer
} Basis;

// What a frame draws into: samples a side of a pixel, one color and one depth a sample.
typedef struct {
    int32_t   width, height;  // in samples
    uint32_t *colors;
    float    *depths;
    float    *projected;  // as in Scratch
    Basis     basis;
    float     scale, center_x, center_y;  // in samples
    float     light[3];
    uint32_t  tones[11];
} Frame;

struct raster_still {
    const raster_model *model;
    Frame               frame;
    Scratch             scratch;  // the frame's
    int32_t             width, height;  // in pixels
    int64_t             drawn;          // triangles of whole drawn so far
};

static float dot(const float first[3], const float second[3]) {
    return first[0] * second[0] + first[1] * second[1] + first[2] * second[2];
}

static void cross(const float first[3], const float second[3], float result[3]) {
    result[0] = first[1] * second[2] - first[2] * second[1];
    result[1] = first[2] * second[0] - first[0] * second[2];
    result[2] = first[0] * second[1] - first[1] * second[0];
}

static void normalize(float vector[3]) {
    float length = sqrtf(dot(vector, vector));
    for (int axis = 0; length > 0 && axis < 3; axis++)
        vector[axis] /= length;
}

static Basis basis_of(raster_view view) {
    float sine_azimuth = sinf(view.azimuth), cosine_azimuth = cosf(view.azimuth);
    float sine_elevation = sinf(view.elevation), cosine_elevation = cosf(view.elevation);
    Basis basis = {
        .right = {cosine_azimuth, 0, -sine_azimuth},
        .toward = {cosine_elevation * sine_azimuth, sine_elevation, cosine_elevation * cosine_azimuth}};
    cross(basis.toward, basis.right, basis.up);
    return basis;
}

// Björn Ottosson's OKLab, from and to encoded sRGB.
static float to_linear(float channel) {
    return channel <= 0.04045f ? channel / 12.92f : powf((channel + 0.055f) / 1.055f, 2.4f);
}

static float to_encoded(float channel) {
    channel = fminf(fmaxf(channel, 0), 1);
    return channel <= 0.0031308f ? channel * 12.92f : 1.055f * powf(channel, 1 / 2.4f) - 0.055f;
}

static void shade_of(const float lit[3], float shade[3]) {
    float red = to_linear(lit[0]), green = to_linear(lit[1]), blue = to_linear(lit[2]);
    float long_cone = cbrtf(0.41222146f * red + 0.53633255f * green + 0.051445995f * blue);
    float middle_cone = cbrtf(0.2119035f * red + 0.6806995f * green + 0.10739696f * blue);
    float short_cone = cbrtf(0.08830246f * red + 0.28171885f * green + 0.6299787f * blue);
    float lightness = 0.21045426f * long_cone + 0.7936178f * middle_cone - 0.004072047f * short_cone;
    float green_red = 1.9779985f * long_cone - 2.4285922f * middle_cone + 0.4505937f * short_cone;
    float blue_yellow = 0.025904037f * long_cone + 0.78277177f * middle_cone - 0.80867577f * short_cone;
    lightness = fmaxf(lightness - SHADE_DROP, 0);
    long_cone = powf(lightness + 0.39633778f * green_red + 0.21580376f * blue_yellow, 3);
    middle_cone = powf(lightness - 0.105561346f * green_red - 0.06385417f * blue_yellow, 3);
    short_cone = powf(lightness - 0.08948418f * green_red - 1.2914855f * blue_yellow, 3);
    shade[0] = to_encoded(4.0767417f * long_cone - 3.3077116f * middle_cone + 0.23096994f * short_cone);
    shade[1] = to_encoded(-1.268438f * long_cone + 2.6097574f * middle_cone - 0.34131938f * short_cone);
    shade[2] = to_encoded(-0.0042960863f * long_cone - 0.7034186f * middle_cone + 1.7076147f * short_cone);
}

// Each tenth from ink's shade to ink, opaque, as R, G, B, A bytes; the thread's last ink's are kept.
static void tones_make(uint32_t ink, uint32_t tones[11]) {
    static _Thread_local struct {
        bool     made;
        uint32_t ink, tones[11];
    } last;
    if (last.made && last.ink == ink) {
        memcpy(tones, last.tones, sizeof last.tones);
        return;
    }
    float lit[3], shade[3];
    for (int channel = 0; channel < 3; channel++)
        lit[channel] = (float)(ink >> (channel * 8) & 0xff) / 255;
    shade_of(lit, shade);
    for (int step = 0; step <= 10; step++) {
        uint32_t tone = 0xffu << 24;
        for (int channel = 0; channel < 3; channel++) {
            float value = shade[channel] + (lit[channel] - shade[channel]) * step / 10;
            tone |= (uint32_t)lroundf(value * 255) << (channel * 8);
        }
        tones[step] = tone;
    }
    last.made = true, last.ink = ink;
    memcpy(last.tones, tones, sizeof last.tones);
}

// Room for count floats, the ones before not kept; nullptr when memory is short.
static float *floats_room(Floats *floats, size_t count) {
    if (count > floats->capacity) {
        free(floats->items);
        floats->items = malloc(count * sizeof *floats->items);
        floats->capacity = floats->items ? count : 0;
    }
    return floats->items;
}

void scratch_free(Scratch *scratch) {
    free(scratch->depths.items);
    free(scratch->projected.items);
    *scratch = (Scratch){0};
}

static bool frame_begin(Frame *frame, Scratch *scratch, raster_view view, uint32_t ink, int32_t width,
                        int32_t height, int32_t samples) {
    size_t count = (size_t)width * samples * height * samples;
    *frame = (Frame){.width = width * samples, .height = height * samples, .basis = basis_of(view),
                     .scale = view.scale * samples, .center_x = view.center_x * samples,
                     .center_y = view.center_y * samples};
    frame->depths = floats_room(&scratch->depths, count);
    if (!frame->depths)
        return false;
    for (size_t sample = 0; sample < count; sample++)
        frame->depths[sample] = -INFINITY;
    for (int axis = 0; axis < 3; axis++)
        frame->light[axis] = frame->basis.right[axis] * LIGHT[0] + frame->basis.up[axis] * LIGHT[1] +
                             frame->basis.toward[axis] * LIGHT[2];
    normalize(frame->light);
    tones_make(ink, frame->tones);
    return true;
}

// Every vertex of shape, in samples and its depth toward the viewer, once a frame.
static bool frame_project(Frame *frame, Scratch *scratch, const raster_model *model, const Shape *shape) {
    const Mesh *mesh = &shape->mesh;
    frame->projected = floats_room(&scratch->projected, (size_t)mesh->vertex_count * 3);
    if (!frame->projected)
        return false;
    for (int64_t vertex = 0; vertex < mesh->vertex_count; vertex++) {
        const float *position = mesh->positions + vertex * 3;
        float        offset[3] = {position[0] - model->center[0], position[1] - model->center[1],
                                  position[2] - model->center[2]};
        float       *projected = frame->projected + vertex * 3;
        projected[0] = frame->center_x + frame->scale * dot(offset, frame->basis.right);
        projected[1] = frame->center_y - frame->scale * dot(offset, frame->basis.up);
        projected[2] = dot(offset, frame->basis.toward);
    }
    return true;
}

// Edge functions over the triangle's box, stepped along each row; sample centers at +0.5, the nearer
// depth winning.
static void triangle_fill(Frame *frame, const float first[3], const float second[3], const float third[3],
                          uint32_t color) {
    float area = (second[0] - first[0]) * (third[1] - first[1]) - (second[1] - first[1]) * (third[0] - first[0]);
    if (!(fabsf(area) >= 1e-8f) || !isfinite(area))
        return;
    int32_t left = (int32_t)fmaxf(floorf(fminf(first[0], fminf(second[0], third[0]))), 0);
    int32_t top = (int32_t)fmaxf(floorf(fminf(first[1], fminf(second[1], third[1]))), 0);
    int32_t right = (int32_t)fminf(ceilf(fmaxf(first[0], fmaxf(second[0], third[0]))), (float)frame->width);
    int32_t bottom = (int32_t)fminf(ceilf(fmaxf(first[1], fmaxf(second[1], third[1]))), (float)frame->height);
    float   inverse = 1 / area;
    // Each weight is across * x + down * y + base, already divided by the area.
    float first_across = -(third[1] - second[1]) * inverse, first_down = (third[0] - second[0]) * inverse;
    float second_across = -(first[1] - third[1]) * inverse, second_down = (first[0] - third[0]) * inverse;
    float first_base = (-(third[0] - second[0]) * second[1] + (third[1] - second[1]) * second[0]) * inverse;
    float second_base = (-(first[0] - third[0]) * third[1] + (first[1] - third[1]) * third[0]) * inverse;
    float depth_across = first_across * (first[2] - third[2]) + second_across * (second[2] - third[2]);
    for (int32_t row = top; row < bottom; row++) {
        float sample_x = left + 0.5f, sample_y = row + 0.5f;
        float weight_first = first_across * sample_x + first_down * sample_y + first_base;
        float weight_second = second_across * sample_x + second_down * sample_y + second_base;
        float depth = weight_first * first[2] + weight_second * second[2] + (1 - weight_first - weight_second) * third[2];
        size_t at = (size_t)row * frame->width + left;
        for (int32_t column = left; column < right; column++, at++) {
            if (weight_first >= 0 && weight_second >= 0 && weight_first + weight_second <= 1 && depth > frame->depths[at]) {
                frame->depths[at] = depth;
                frame->colors[at] = color;
            }
            weight_first += first_across, weight_second += second_across, depth += depth_across;
        }
    }
}

// Triangles first to last of shape, each in the tone its side toward the viewer takes from the light.
static void triangles_draw(Frame *frame, const Shape *shape, int64_t first, int64_t last) {
    const Mesh *mesh = &shape->mesh;
    for (int64_t triangle = first; triangle < last; triangle++) {
        const float *normal = shape->normals + triangle * 3;
        float        facing = dot(normal, frame->basis.toward) < 0 ? -1 : 1;
        float        light = facing * dot(normal, frame->light);
        float        step = fminf(fmaxf((light + 0.3f) / 1.25f, 0), 1) * 10 + 0.5f;  // NaN for no normal: 0
        const uint32_t *corners = mesh->corners + triangle * 3;
        triangle_fill(frame, frame->projected + (size_t)corners[0] * 3, frame->projected + (size_t)corners[1] * 3,
                      frame->projected + (size_t)corners[2] * 3, frame->tones[step >= 0 ? (int)step : 0]);
    }
}

static bool side_fits(int32_t side) {
    return side >= 1 && side <= RASTER_MODEL_SIDE_MAXIMUM;
}

raster_view raster_model_home(const raster_model *model, int32_t width, int32_t height) {
    float shorter = (float)(width < height ? width : height);
    float scale = model && model->radius > 0 ? FILL * shorter / (2 * model->radius) : 1;
    return (raster_view){.azimuth = (float)M_PI / 4, .elevation = atanf(1 / sqrtf(2)), .scale = scale,
                         .center_x = width / 2.0f, .center_y = height / 2.0f};
}

bool raster_model_draw_moving(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                              int32_t height, uint32_t *pixels) {
    if (!model || !pixels || !side_fits(width) || !side_fits(height))
        return false;
    raster_model *owner = (raster_model *)model;  // const to the caller, but raster_model_open's to write
    Scratch      *scratch = &owner->moving_scratch;
    Frame         frame;
    pthread_mutex_lock(&owner->moving_mutex);
    bool ready = frame_begin(&frame, scratch, view, ink, width, height, 1) &&
                 frame_project(&frame, scratch, model, model->moving);
    if (ready) {
        frame.colors = pixels;
        memset(pixels, 0, (size_t)width * height * sizeof *pixels);
        triangles_draw(&frame, model->moving, 0, model->moving->mesh.triangle_count);
    }
    pthread_mutex_unlock(&owner->moving_mutex);
    return ready;
}

raster_still *raster_still_begin(const raster_model *model, raster_view view, uint32_t ink, int32_t width,
                                 int32_t height) {
    if (!model || !side_fits(width) || !side_fits(height))
        return nullptr;
    raster_still *still = calloc(1, sizeof *still);
    if (!still)
        return nullptr;
    *still = (raster_still){.model = model, .width = width, .height = height};
    if (!frame_begin(&still->frame, &still->scratch, view, ink, width, height, STILL_SAMPLES) ||
        !(still->frame.colors = calloc((size_t)still->frame.width * still->frame.height, sizeof(uint32_t))) ||
        !frame_project(&still->frame, &still->scratch, model, &model->whole)) {
        raster_still_end(still);
        return nullptr;
    }
    return still;
}

bool raster_still_step(raster_still *still, int64_t triangle_count) {
    if (!still)
        return true;
    int64_t whole = still->model->whole.mesh.triangle_count, left = whole - still->drawn;
    int64_t count = triangle_count < 0 ? 0 : triangle_count < left ? triangle_count : left;
    triangles_draw(&still->frame, &still->model->whole, still->drawn, still->drawn + count);
    still->drawn += count;
    return still->drawn == whole;
}

// Each pixel the average of its samples, colors weighted by coverage so edges fade to clear.
bool raster_still_resolve(const raster_still *still, uint32_t *pixels) {
    if (!still || !pixels)
        return false;
    const Frame *frame = &still->frame;
    for (int32_t row = 0; row < still->height; row++)
        for (int32_t column = 0; column < still->width; column++) {
            uint32_t sums[3] = {0}, covered = 0;
            for (int32_t below = 0; below < STILL_SAMPLES; below++)
                for (int32_t across = 0; across < STILL_SAMPLES; across++) {
                    uint32_t sample = frame->colors[(size_t)(row * STILL_SAMPLES + below) * frame->width +
                                                    column * STILL_SAMPLES + across];
                    if (!(sample >> 24))
                        continue;
                    covered++;
                    for (int channel = 0; channel < 3; channel++)
                        sums[channel] += sample >> (channel * 8) & 0xff;
                }
            uint32_t pixel = 0;
            if (covered) {
                pixel = (covered * 255 / (STILL_SAMPLES * STILL_SAMPLES)) << 24;
                for (int channel = 0; channel < 3; channel++)
                    pixel |= (sums[channel] + covered / 2) / covered << (channel * 8);
            }
            pixels[(size_t)row * still->width + column] = pixel;
        }
    return true;
}

void raster_still_end(raster_still *still) {
    if (!still)
        return;
    free(still->frame.colors);
    scratch_free(&still->scratch);
    free(still);
}
