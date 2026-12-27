// Time MuPDF device callbacks on a real page, without changing the PDF or its paint order.
#define _POSIX_C_SOURCE 200809L
#include <mupdf/fitz.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    double shade, clip, pop, group, boxes;
    int shades, clips, groups;
    fz_rect page;
} Stats;

typedef struct {
    fz_device base;
    Stats *stats;
} Probe;

typedef struct {
    fz_device base;
    fz_rect page, box;
    size_t triangles;
    double area;
    int shades;
} Geometry;

static double now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return 1000.0 * t.tv_sec + t.tv_nsec / 1e6;
}

static double area(fz_rect rect)
{
    return fz_is_empty_rect(rect) ? 0 : (double)(rect.x1 - rect.x0) * (rect.y1 - rect.y0);
}

// Intersect a convex polygon with one side of the device scissor.
static int cut(fz_point *in, int n, fz_point *out, int axis, float edge, int sign)
{
    int count = 0;
    for (int i = 0; i < n; ++i) {
        fz_point a = in[i], b = in[(i + 1) % n];
        double u = sign * ((axis ? a.y : a.x) - edge);
        double v = sign * ((axis ? b.y : b.x) - edge);
        if (u >= 0)
            out[count++] = a;
        if ((u > 0 && v < 0) || (u < 0 && v > 0)) {
            double t = u / (u - v);
            out[count++] = (fz_point){a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)};
        }
    }
    return count;
}

// The intersection has at most 7 corners. Allow two outputs per input
// for each cut even if rounding disrupts convexity. Count overlaps.
static void triangle(fz_context *ctx, void *arg, fz_vertex *a, fz_vertex *b, fz_vertex *c)
{
    (void)ctx;
    Geometry *g = arg;
    ++g->triangles;
    fz_point p[3 << 4] = {a->p, b->p, c->p}, q[3 << 3];
    int n = cut(p, 3, q, 0, g->box.x0, 1);
    n = cut(q, n, p, 0, g->box.x1, -1);
    n = cut(p, n, q, 1, g->box.y0, 1);
    n = cut(q, n, p, 1, g->box.y1, -1);
    double twice = 0;
    for (int i = 0; i < n; ++i) {
        fz_point u = p[i], v = p[(i + 1) % n];
        twice += (double)u.x * v.y - (double)u.y * v.x;
    }
    g->area += 0.5 * fabs(twice);
}

static void geometry(fz_context *ctx, fz_device *dev, fz_shade *mesh, fz_matrix m, float a, fz_color_params params)
{
    (void)a;
    (void)params;
    Geometry *g = (Geometry *)dev;
    fz_rect scope = fz_intersect_rect(g->page, fz_device_current_scissor(ctx, dev));
    g->box = fz_intersect_rect(scope, fz_bound_shade(ctx, mesh, m));
    ++g->shades;
    if (!fz_is_empty_rect(g->box))
        fz_process_shade(ctx, mesh, m, g->box, NULL, triangle, g);
}

static void shade(fz_context *ctx, fz_device *dev, fz_shade *mesh, fz_matrix m, float a, fz_color_params params)
{
    Stats *s = ((Probe *)dev)->stats;
    fz_rect scope = fz_intersect_rect(s->page, fz_device_current_scissor(ctx, dev));
    s->boxes += area(fz_intersect_rect(scope, fz_bound_shade(ctx, mesh, m))) / area(s->page);
    ++s->shades;
    double start = now_ms();
    fz_fill_shade(ctx, dev->passthrough, mesh, m, a, params);
    s->shade += now_ms() - start;
}

static void clip(fz_context *ctx, fz_device *dev, const fz_path *path, int even_odd, fz_matrix m, fz_rect box)
{
    Stats *s = ((Probe *)dev)->stats;
    ++s->clips;
    double start = now_ms();
    fz_clip_path(ctx, dev->passthrough, path, even_odd, m, box);
    s->clip += now_ms() - start;
}

static void pop(fz_context *ctx, fz_device *dev)
{
    double start = now_ms();
    fz_pop_clip(ctx, dev->passthrough);
    ((Probe *)dev)->stats->pop += now_ms() - start;
}

static void begin(fz_context *ctx, fz_device *dev, fz_rect box, fz_colorspace *cs, int iso, int ko, int mode, float a)
{
    Stats *s = ((Probe *)dev)->stats;
    ++s->groups;
    double start = now_ms();
    fz_begin_group(ctx, dev->passthrough, box, cs, iso, ko, mode, a);
    s->group += now_ms() - start;
}

static void end(fz_context *ctx, fz_device *dev)
{
    double start = now_ms();
    fz_end_group(ctx, dev->passthrough);
    ((Probe *)dev)->stats->group += now_ms() - start;
}

static double play(fz_context *ctx, fz_display_list *list, fz_pixmap *pix, fz_matrix m, Stats *s)
{
    fz_device *draw = fz_new_draw_device(ctx, fz_identity, pix);
    fz_device *dev = draw;
    if (s) {
        Probe *p = fz_new_derived_passthrough_device(ctx, draw, Probe);
        fz_drop_device(ctx, draw);
        p->stats = s;
        dev = &p->base;
        dev->fill_shade = shade;
        dev->clip_path = clip;
        dev->pop_clip = pop;
        dev->begin_group = begin;
        dev->end_group = end;
    }
    fz_clear_pixmap_with_value(ctx, pix, 255);
    double start = now_ms();
    fz_try(ctx) {
        fz_run_display_list(ctx, list, dev, m, fz_infinite_rect, NULL);
        fz_close_device(ctx, dev);
    }
    fz_always(ctx)
        fz_drop_device(ctx, dev);
    fz_catch(ctx)
        fz_rethrow(ctx);
    return now_ms() - start;
}

static void profile(fz_context *ctx, fz_display_list *list, fz_rect page, int width, double list_ms)
{
    float scale = width / (page.x1 - page.x0);
    fz_matrix m = fz_scale(scale, scale);
    Stats s = {.page = fz_transform_rect(page, m)};
    fz_irect box = fz_round_rect(s.page);
    fz_pixmap *pix = fz_new_pixmap_with_bbox(ctx, fz_device_rgb(ctx), box, NULL, 0);
    double elapsed = play(ctx, list, pix, m, &s);
    fz_pixmap *ref = fz_new_pixmap_with_bbox(ctx, fz_device_rgb(ctx), box, NULL, 0);
    double plain = play(ctx, list, ref, m, NULL);
    for (int y = 0; y < pix->h; ++y) {
        if (memcmp(ref->samples + y * ref->stride, pix->samples + y * pix->stride, (size_t)pix->w * pix->n))
            fz_throw(ctx, FZ_ERROR_GENERIC, "profiled pixels differ on row %d", y);
    }
    fz_drop_pixmap(ctx, pix);
    fz_drop_pixmap(ctx, ref);
    // Decode triangles separately, after both timed passes.
    Geometry *g = fz_new_derived_device(ctx, Geometry);
    g->base.fill_shade = geometry;
    g->page = s.page;
    fz_run_display_list(ctx, list, &g->base, m, fz_infinite_rect, NULL);
    fz_close_device(ctx, &g->base);
    if (s.shades != g->shades)
        fz_throw(ctx, FZ_ERROR_GENERIC, "geometry and drawing visits differ");
    printf("%d\t%d\t%d\t%d\t%.4f\t%zu\t%.4f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\n",
           width, s.shades, s.clips, s.groups, s.boxes, g->triangles, g->area / area(s.page),
           list_ms, elapsed, s.shade, s.clip, s.pop, s.group, plain);
    fz_drop_device(ctx, &g->base);
}

static int positive(fz_context *ctx, const char *arg)
{
    char *endp;
    long v = strtol(arg, &endp, 10);
    if (*endp || v <= 0 || v > INT_MAX)
        fz_throw(ctx, FZ_ERROR_ARGUMENT, "expected a positive integer, got %s", arg);
    return (int)v;
}

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "Usage: %s file.pdf page width [width ...]\n", argv[0]);
        return 1;
    }
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx)
        return 1;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        fz_document *doc = fz_open_document(ctx, argv[1]);
        fz_page *page = fz_load_page(ctx, doc, positive(ctx, argv[2]) - 1);
        double start = now_ms();
        fz_display_list *list = fz_new_display_list_from_page(ctx, page);
        double list_ms = now_ms() - start;
        puts("width\tshades\tclips\tgroups\tbox_pages\ttriangles\ttri_pages\tlist_ms\tplay_ms\tshade_ms\tclip_ms\tpop_ms\tgroup_ms\tplain_ms");
        for (int i = 3; i < argc; ++i)
            profile(ctx, list, fz_bound_page(ctx, page), positive(ctx, argv[i]), list_ms);
        fz_drop_display_list(ctx, list);
        fz_drop_page(ctx, page);
        fz_drop_document(ctx, doc);
    }
    fz_catch(ctx) {
        fprintf(stderr, "%s\n", fz_caught_message(ctx));
        fz_drop_context(ctx);
        return 1;
    }
    fz_drop_context(ctx);
    return 0;
}
