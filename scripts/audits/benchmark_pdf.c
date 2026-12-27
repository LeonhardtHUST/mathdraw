// Measure MuPDF display-list playback separately from page loading and parsing.
// Build with cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o target/benchmark_pdf
#define _POSIX_C_SOURCE 200809L
#include <mupdf/fitz.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static double milliseconds(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return 1000.0 * t.tv_sec + t.tv_nsec / 1000000.0;
}

static void draw(fz_context *ctx, fz_display_list *list, fz_rect page, double scale)
{
    if (scale < 0)
        scale = -scale / (page.x1 - page.x0);
    fz_matrix ctm = fz_scale(scale, scale);
    fz_irect box = fz_round_rect(fz_transform_rect(page, ctm));
    double start = milliseconds();
    fz_pixmap *pixels = fz_new_pixmap_with_bbox(ctx, fz_device_rgb(ctx), box, NULL, 0);
    fz_clear_pixmap_with_value(ctx, pixels, 255);
    fz_device *dev = fz_new_draw_device(ctx, fz_identity, pixels);
    fz_run_display_list(ctx, list, dev, ctm, fz_infinite_rect, NULL);
    fz_close_device(ctx, dev);
    fz_drop_device(ctx, dev);
    printf("\t%dx%d\t%.3f", box.x1 - box.x0, box.y1 - box.y0, milliseconds() - start);
    fz_drop_pixmap(ctx, pixels);
}

static void measure(fz_context *ctx, const char *file, int requested, char **scales)
{
    double start = milliseconds();
    fz_document *doc = fz_open_document(ctx, file);
    double open_ms = milliseconds() - start;
    int count = fz_count_pages(ctx, doc);
    if (requested > count)
        fz_throw(ctx, FZ_ERROR_ARGUMENT, "page %d exceeds %d pages", requested, count);
    fprintf(stderr, "MuPDF %s, %s, %d pages, open %.3f ms\n", FZ_VERSION, file, count, open_ms);
    printf("page\tload_ms\tlist_ms");
    for (int i = 0; scales[i]; ++i)
        printf("\tsize_%d\tdraw_ms_%d", i + 1, i + 1);
    puts("");
    for (int i = requested ? requested : 1; i <= (requested ? requested : count); ++i) {
        double a = milliseconds();
        fz_page *page = fz_load_page(ctx, doc, i - 1);
        double b = milliseconds();
        fz_display_list *list = fz_new_display_list_from_page(ctx, page);
        printf("%d\t%.3f\t%.3f", i, b - a, milliseconds() - b);
        fz_rect bounds = fz_bound_page(ctx, page);
        for (int j = 0; scales[j]; ++j)
            draw(ctx, list, bounds, strtod(scales[j], NULL));
        puts("");
        fflush(stdout);
        fz_drop_display_list(ctx, list);
        fz_drop_page(ctx, page);
    }
    fz_drop_document(ctx, doc);
}

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "Usage: %s input.pdf page-or-0 scale-or-negative-width [...]\n", argv[0]);
        return 1;
    }
    char *end;
    long page = strtol(argv[2], &end, 10);
    if (*end || end == argv[2] || page < 0 || page > INT_MAX) {
        fprintf(stderr, "Invalid page number: %s\n", argv[2]);
        return 1;
    }
    for (int i = 3; i < argc; ++i) {
        double scale = strtod(argv[i], &end);
        if (*end || !isfinite(scale) || scale == 0) {
            fprintf(stderr, "Invalid scale: %s\n", argv[i]);
            return 1;
        }
    }
    fz_context *ctx = fz_new_context(NULL, NULL, FZ_STORE_DEFAULT);
    if (!ctx)
        return 1;
    fz_try(ctx) {
        fz_register_document_handlers(ctx);
        measure(ctx, argv[1], (int)page, argv + 3);
    }
    fz_catch(ctx) {
        fprintf(stderr, "%s\n", fz_caught_message(ctx));
        fz_drop_context(ctx);
        return 1;
    }
    fz_drop_context(ctx);
    return 0;
}
