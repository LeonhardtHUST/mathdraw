mod drawing;
mod mesh_shading;
mod overlay;
mod resources;
mod text;
pub use mesh_shading::CoordBits;
pub use text::{PdfError, PdfFont, PdfOccurrence, PdfReport, PdfTextMode};

/// Internal PDF encoding controls for shading precision.
#[derive(Clone, Copy, Debug)]
pub struct PdfExportOptions {
    pub coord_bits: CoordBits,
}

impl Default for PdfExportOptions {
    fn default() -> Self {
        Self { coord_bits: CoordBits::DEFAULT }
    }
}

use crate::ViewportPanel;
use mathdraw_core::TransparencyMode;
use mathdraw_core::{Ink, Paint, PathCmd};
use pdf_writer::{Content, Filter, Name, Pdf, Rect, Ref};

use self::drawing::{
    draw_beziers_stream, draw_colored_curve_segment, draw_edges_stream, draw_filled_poly_stream, draw_polylines_stream,
    draw_wrapped_raster_stream, emit_clip_contours_pdf, emit_sheet_tris, PdfPanelFrame,
};
use self::resources::{write_page_resources, write_pdf_indirect_objects, FormKind, PdfRenderCtx};

struct OpaqueSheet<'a> {
    flat: Option<&'a mathdraw_core::scene::ProjectedMesh2D>,
    tris: &'a [mathdraw_core::scene::ProjectedTri2D],
}

#[derive(Default)]
struct OpaqueRun<'a> {
    sheets: Vec<OpaqueSheet<'a>>,
}

fn collect_real_opaque_tris(sheets: &[OpaqueSheet<'_>]) -> Vec<mathdraw_core::scene::ProjectedTri2D> {
    let total: usize = sheets.iter().map(|s| s.tris.len()).sum();
    let mut out = Vec::with_capacity(total);
    for s in sheets {
        for tri in s.tris {
            let mut t = tri.clone();
            if s.flat.is_some() {
                t.vertex_colors = [t.color; 3];
            }
            out.push(t);
        }
    }
    out
}

fn flush_opaque_run(run: &mut OpaqueRun<'_>, content: &mut Content, frame: PdfPanelFrame, ctx: &mut PdfRenderCtx) {
    match run.sheets.as_slice() {
        [] => {}
        [OpaqueSheet { flat: Some(mesh), tris }] => emit_sheet_tris(content, mesh, tris, frame, ctx),
        sheets => {
            let merged;
            let tris = if let [one] = sheets {
                one.tris
            } else {
                merged = collect_real_opaque_tris(sheets);
                &merged
            };
            drawing::emit_gouraud(content, tris, 1., TransparencyMode::PerFacet, frame, ctx);
        }
    }
    run.sheets.clear();
}

fn paint_curve(
    content: &mut Content,
    curve: &mathdraw_core::ProjectedCurve2D,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    if !curve.visible_clip.is_empty() {
        content.save_state();
        emit_clip_contours_pdf(content, &curve.visible_clip, ox, oy);
    }
    let mut plain_lines = Vec::new();
    for seg in curve.segments.iter().filter(|s| s.visible) {
        if let Some(ref cols) = seg.colors {
            draw_colored_curve_segment(content, seg, cols, &curve.visible_stroke, ox, oy, ctx);
        } else {
            plain_lines.push(seg);
        }
    }
    draw_polylines_stream(content, &plain_lines, &curve.visible_stroke, ox, oy, ctx);
    if !curve.visible_clip.is_empty() {
        content.restore_state();
    }
}

fn paint_sequence(
    content: &mut Content,
    items: &[Paint],
    clip: Option<&[PathCmd]>,
    frame: PdfPanelFrame,
    ctx: &mut PdfRenderCtx,
) {
    let mut run = OpaqueRun::default();
    for p in items.iter().filter(|p| p.visible()) {
        match &p.ink {
            Ink::Surface(sheet) if sheet.alpha() >= 1. => {
                let flat =
                    (sheet.mesh.material.shading == mathdraw_core::ShadingMode::Faceted).then_some(sheet.mesh.as_ref());
                run.sheets.push(OpaqueSheet { flat, tris: sheet.triangles() });
            }
            Ink::Triangles(tris) => overlay::emit_tri_batch(&mut run, content, tris, frame, ctx),
            ink => {
                flush_opaque_run(&mut run, content, frame, ctx);
                paint_ink(content, ink, p.opacity, clip, frame, ctx);
            }
        }
        if ctx.failure.is_some() {
            return;
        }
    }
    flush_opaque_run(&mut run, content, frame, ctx);
}

fn paint_ink(
    content: &mut Content,
    ink: &Ink,
    opacity: f32,
    clip: Option<&[PathCmd]>,
    frame: PdfPanelFrame,
    ctx: &mut PdfRenderCtx,
) {
    let PdfPanelFrame { ox, oy, vp } = frame;
    if opacity < 1. {
        composite(content, opacity, ox, oy, vp, ctx, |form, ctx| {
            paint_ink(form, ink, 1., clip, PdfPanelFrame { ox: 0., oy: 0., vp }, ctx);
        });
        return;
    }
    match ink {
        Ink::Group(group) => {
            content.save_state();
            let path = group.clip.as_deref().map(Vec::as_slice);
            if let Some(cmds) = path {
                overlay::apply_clip(content, cmds, group.rule, ox, oy);
            }
            paint_sequence(content, &group.items, path, frame, ctx);
            content.restore_state();
        }
        Ink::Surface(sheet) => {
            drawing::emit_gouraud(content, sheet.triangles(), sheet.alpha(), TransparencyMode::PerFacet, frame, ctx)
        }
        Ink::Edges(sheet) => {
            if let Some(style) = &sheet.mesh.material.mesh_edge {
                draw_edges_stream(content, sheet.edges(), style.style(), ox, oy, ctx);
            }
        }
        Ink::Path(path) => overlay::emit_path_item(content, path, ox, oy, ctx),
        Ink::Bands(bands) => {
            for band in bands.iter() {
                overlay::emit_path_item(content, &band.path, ox, oy, ctx);
            }
        }
        Ink::Stamp(stamp) => overlay::emit_stamp(content, stamp, clip, ox, oy, ctx),
        Ink::Polys(polys) => {
            for poly in polys.iter() {
                draw_filled_poly_stream(content, poly, ox, oy, vp, ctx);
            }
        }
        Ink::Raster(raster) => draw_wrapped_raster_stream(content, raster, ox, oy, ctx),
        Ink::Outline(outline) => draw_beziers_stream(content, &outline.paths, &outline.stroke, ox, oy, ctx),
        Ink::Curve(curve) => paint_curve(content, curve, ox, oy, ctx),
        Ink::Triangles(_) => unreachable!("triangle batches are consumed by the mesh run"),
    }
}

fn composite(
    content: &mut Content,
    opacity: f32,
    ox: f32,
    oy: f32,
    vp: (f32, f32),
    ctx: &mut PdfRenderCtx,
    draw: impl FnOnce(&mut Content, &mut PdfRenderCtx),
) {
    let name = ctx.form(Rect::new(0., 0., vp.0, vp.1), FormKind::Isolated, draw);
    let gs = ctx.gs_name_for(opacity);
    content.save_state();
    content.set_parameters(Name(gs.as_bytes()));
    content.transform([1., 0., 0., 1., ox, oy]);
    content.x_object(Name(name.as_bytes()));
    content.restore_state();
}

fn draw_viewport_panel(content: &mut Content, panel: &ViewportPanel<'_>, ctx: &mut PdfRenderCtx) {
    let (ox, oy) = (panel.offset_x_pt, panel.offset_y_pt);
    let vp = (panel.scene.viewport_pt.0 as f32, panel.scene.viewport_pt.1 as f32);
    let frame = PdfPanelFrame { ox, oy, vp };
    for layer in &panel.scene.layers {
        ctx.anti_seam_bevel_pt = layer.tuning.anti_seam_bevel_pt.max(0.);
        ctx.max_visibility_memory_bytes = layer.tuning.max_visibility_memory_bytes;
        paint_sequence(content, &layer.surround, None, frame, ctx);
        content.save_state();
        content.rect(ox, oy, vp.0, vp.1);
        content.clip_nonzero();
        content.end_path();
        paint_sequence(content, &layer.paint, None, frame, ctx);
        content.restore_state();
    }
}

/// Encodes one or more physical-pt viewport panels into a pure-vector PDF byte stream.
pub fn write_vector_pdf(
    page_w_pt: f32,
    page_h_pt: f32,
    panels: &[ViewportPanel<'_>],
    mode: PdfTextMode,
) -> Result<(Vec<u8>, PdfReport), PdfError> {
    write_vector_pdf_with_options(page_w_pt, page_h_pt, panels, mode, PdfExportOptions::default())
}

/// Encodes panels into a pure-vector PDF byte stream with explicit shading/outline options.
pub fn write_vector_pdf_with_options(
    page_w_pt: f32,
    page_h_pt: f32,
    panels: &[ViewportPanel<'_>],
    mode: PdfTextMode,
    options: PdfExportOptions,
) -> Result<(Vec<u8>, PdfReport), PdfError> {
    let export_t = std::env::var_os("MATHDRAW_PROFILE").map(|_| std::time::Instant::now());
    let mut pdf = Pdf::new();
    let (catalog_id, pages_id, page_id, content_id) = (Ref::new(1), Ref::new(2), Ref::new(3), Ref::new(4));
    let mut ctx = PdfRenderCtx::new(5);
    ctx.coord_bits = options.coord_bits;
    ctx.text = text::TextPlan::prepare(panels, mode, &mut pdf, &mut ctx)?;
    let mut page_content = Content::new();

    // Pure white page background.
    page_content.save_state();
    page_content.set_fill_rgb(1.0, 1.0, 1.0);
    page_content.rect(0.0, 0.0, page_w_pt, page_h_pt);
    page_content.fill_nonzero();
    page_content.restore_state();

    let mut forms = std::collections::HashMap::new();
    for (panel, source) in panels.iter().zip(crate::repeated_panels(panels)) {
        let Some(id) = source else {
            draw_viewport_panel(&mut page_content, panel, &mut ctx);
            continue;
        };
        let name = forms.entry(id).or_insert_with(|| {
            let scene = panel.scene;
            let (w, h) = scene.viewport_pt;
            // Round the form bounds outwards to preserve antialiased border pixels.
            let pad = (scene.layers.iter().map(|l| l.tuning.panel_border_width_pt).fold(0., f32::max) / 2.).ceil();
            let bbox = Rect::new(-pad, -pad, w as f32 + pad, h as f32 + pad);
            ctx.form(bbox, FormKind::Plain, |content, ctx| {
                let local = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene };
                draw_viewport_panel(content, &local, ctx);
            })
        });
        page_content.save_state();
        page_content.transform([1., 0., 0., 1., panel.offset_x_pt, panel.offset_y_pt]);
        page_content.x_object(Name(name.as_bytes()));
        page_content.restore_state();
    }

    if let Some(error) = ctx.failure.take() {
        return Err(error);
    }
    pdf.catalog(catalog_id).pages(pages_id);
    pdf.pages(pages_id).kids([page_id]).count(1);
    write_page_resources(&mut pdf, page_id, pages_id, content_id, Rect::new(0.0, 0.0, page_w_pt, page_h_pt), &ctx);
    write_pdf_indirect_objects(&mut pdf, &mut ctx)?;

    let page_bytes = ctx.flate.compress(&page_content.finish())?;
    pdf.stream(content_id, page_bytes).filter(Filter::FlateDecode);
    let out = pdf.finish();
    if let Some(t) = export_t {
        eprintln!(
            "profile_export type4_streams={} pdf_export_us={} pdf_bytes={}",
            ctx.shading_count(),
            t.elapsed().as_micros(),
            out.len(),
        );
    }
    Ok((out, ctx.text.report))
}
