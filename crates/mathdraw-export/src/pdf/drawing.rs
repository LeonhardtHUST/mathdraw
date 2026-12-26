use glam::DVec2;
use mathdraw_core::clip_contour::{gouraud_layers, ClipContour2D, GouraudLayer};
use mathdraw_core::scene::{ProjectedEdge2D, ProjectedMesh2D, ProjectedTri2D};
use mathdraw_core::{
    ColorRgba, LineCap, LineJoin, ProjectedRaster2D, ScreenTolerancePt, ShadingMode, StrokeStyle, TransparencyMode,
};
use pdf_writer::types::{LineCapStyle, LineJoinStyle};
use pdf_writer::{Content, Name, Rect, Ref};

use super::mesh_shading::{encode_flat_stream_bits, encode_gouraud_stream_bits};
use super::resources::PdfRenderCtx;

/// Underpaint adjacent facets in a single mesh so subpixel antialiasing
/// blends with the local surface color. Apply transparency only outside the form.
fn draw_triangles_stream(
    content: &mut Content,
    tris: &[ProjectedTri2D],
    offset: (f32, f32),
    underpaint: bool,
    bevel_pt: f32,
    ctx: &mut PdfRenderCtx,
    form: Option<&mut Vec<(String, Ref)>>,
) {
    let (ox, oy) = offset;
    if underpaint && tris.len() > 1 {
        let sh =
            ctx.register_shading(encode_flat_stream_bits(tris, ox as f64, oy as f64, ctx.coord_bits), form.is_none());
        content.shading(Name(sh.0.as_bytes()));
        if let Some(refs) = form {
            refs.push(sh);
        }
    }
    let use_bevel = bevel_pt > 0.0;
    if use_bevel {
        content.set_line_width(bevel_pt);
        content.set_line_join(LineJoinStyle::BevelJoin);
    }

    for tri in tris {
        let c = tri.color;
        content.set_fill_rgb(c.r, c.g, c.b);
        if use_bevel {
            content.set_stroke_rgb(c.r, c.g, c.b);
        }
        content.move_to(ox + tri.p[0].x as f32, oy + tri.p[0].y as f32);
        content.line_to(ox + tri.p[1].x as f32, oy + tri.p[1].y as f32);
        content.line_to(ox + tri.p[2].x as f32, oy + tri.p[2].y as f32);
        content.close_path();
        if use_bevel {
            content.fill_nonzero_and_stroke();
        } else {
            content.fill_nonzero();
        }
    }
}

// Projected outlines and their clips share a single physical grid, so a
// boundary point has the same representation in every path on the page.
struct PathGrid {
    offset: DVec2,
}

impl PathGrid {
    const SCALE: f32 = ScreenTolerancePt::PDF_PATH_GRID_PER_PT as f32;

    fn begin(content: &mut Content, ox: f32, oy: f32) -> Self {
        let unit = Self::SCALE.recip();
        content.transform([unit, 0., 0., unit, 0., 0.]);
        Self { offset: DVec2::new(f64::from(ox), f64::from(oy)) }
    }

    fn end(content: &mut Content) {
        content.transform([Self::SCALE, 0., 0., Self::SCALE, 0., 0.]);
    }

    fn stroke(content: &mut Content, ox: f32, oy: f32, style: &StrokeStyle, gs: &str) -> Self {
        content.save_state();
        content.set_parameters(Name(gs.as_bytes()));
        let grid = Self::begin(content, ox, oy);
        apply_pen(content, style, Self::SCALE);
        grid
    }

    fn point(&self, p: DVec2) -> DVec2 {
        ((p + self.offset) * ScreenTolerancePt::PDF_PATH_GRID_PER_PT).round()
    }

    fn polyline(&self, content: &mut Content, points: &[DVec2]) {
        let a = self.point(points[0]);
        content.move_to(a.x as f32, a.y as f32);
        for &p in &points[1..] {
            let b = self.point(p);
            content.line_to(b.x as f32, b.y as f32);
        }
    }
}

pub(super) fn apply_pen(content: &mut Content, style: &StrokeStyle, scale: f32) {
    content.set_stroke_rgb(style.color.r, style.color.g, style.color.b);
    apply_line_geometry(content, style, scale);
}

fn dash_pattern(content: &mut Content, style: &StrokeStyle, offset: f64, scale: f32) {
    content.set_dash_pattern(style.dash_pt.iter().map(|v| v * scale), style.dash_phase(offset) * scale);
}

fn apply_line_geometry(content: &mut Content, style: &StrokeStyle, scale: f32) {
    content.set_line_width(style.width_pt * scale);
    content.set_line_cap(match style.line_cap {
        LineCap::Butt => LineCapStyle::ButtCap,
        LineCap::Round => LineCapStyle::RoundCap,
        LineCap::Square => LineCapStyle::ProjectingSquareCap,
    });
    content.set_line_join(match style.line_join {
        LineJoin::Miter => LineJoinStyle::MiterJoin,
        LineJoin::Round => LineJoinStyle::RoundJoin,
        LineJoin::Bevel => LineJoinStyle::BevelJoin,
    });
    content.set_miter_limit(style.miter_limit);
    if !style.dash_pt.is_empty() {
        dash_pattern(content, style, 0., scale);
    }
}

pub(super) fn draw_edges_stream(
    content: &mut Content,
    edges: &[ProjectedEdge2D],
    style: &StrokeStyle,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    if edges.is_empty() {
        return;
    }
    let gs = ctx.gs_name_for(style.color.a);
    let grid = PathGrid::stroke(content, ox, oy, style, &gs);
    for e in edges {
        grid.polyline(content, &[e.a, e.b]);
    }
    content.stroke();
    content.restore_state();
}

pub(super) fn draw_beziers_stream(
    content: &mut Content,
    beziers: &mathdraw_core::silhouette::SilhouettePaths,
    style: &StrokeStyle,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    if beziers.is_empty() {
        return;
    }
    let gs = ctx.gs_name_for(style.color.a);
    let grid = PathGrid::stroke(content, ox, oy, style, &gs);
    for run in beziers.runs() {
        let a = grid.point(run[0].p0);
        content.move_to(a.x as f32, a.y as f32);
        for b in run {
            let [x, y] = grid.point(b.p3).as_vec2().to_array();
            if b.is_line() {
                content.line_to(x, y);
            } else {
                let [x1, y1] = grid.point(b.p1).as_vec2().to_array();
                let [x2, y2] = grid.point(b.p2).as_vec2().to_array();
                content.cubic_to(x1, y1, x2, y2, x, y);
            }
        }
    }
    content.stroke();
    content.restore_state();
}

pub(super) fn draw_polylines_stream(
    content: &mut Content,
    polylines: &[&mathdraw_core::CurveSegment2D],
    style: &StrokeStyle,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    if polylines.is_empty() {
        return;
    }
    let gs = ctx.gs_name_for(style.color.a);
    let grid = PathGrid::stroke(content, ox, oy, style, &gs);
    let dashed = !style.dash_pt.is_empty();
    for seg in polylines {
        let pts = &seg.points;
        if pts.len() < 2 {
            continue;
        }
        if dashed {
            dash_pattern(content, style, seg.dash_offset_pt, PathGrid::SCALE);
        }
        grid.polyline(content, pts);
        if dashed {
            content.stroke();
        }
    }
    if !dashed {
        content.stroke();
    }
    content.restore_state();
}

fn emit_solid_poly_tris(content: &mut Content, tris: &[[DVec2; 3]], color: ColorRgba, ox: f32, oy: f32, bevel_pt: f32) {
    let use_bevel = bevel_pt > 0.0;
    content.set_fill_rgb(color.r, color.g, color.b);
    if use_bevel {
        content.set_stroke_rgb(color.r, color.g, color.b);
        content.set_line_width(bevel_pt);
        content.set_line_join(LineJoinStyle::BevelJoin);
    }
    for tri in tris {
        content.move_to(ox + tri[0].x as f32, oy + tri[0].y as f32);
        content.line_to(ox + tri[1].x as f32, oy + tri[1].y as f32);
        content.line_to(ox + tri[2].x as f32, oy + tri[2].y as f32);
        content.close_path();
        if use_bevel {
            content.fill_nonzero_and_stroke();
        } else {
            content.fill_nonzero();
        }
    }
}

fn emit_poly_contours(content: &mut Content, contours: &[Vec<DVec2>], color: ColorRgba, ox: f32, oy: f32) {
    content.set_fill_rgb(color.r, color.g, color.b);
    let grid = PathGrid::begin(content, ox, oy);
    let mut has_any = false;
    for ring in contours {
        if ring.len() < 3 {
            continue;
        }
        grid.polyline(content, ring);
        content.close_path();
        has_any = true;
    }
    if has_any {
        content.fill_even_odd();
    }
}

pub(super) fn draw_filled_poly_stream(
    content: &mut Content,
    poly: &mathdraw_core::ProjectedPoly2D,
    ox: f32,
    oy: f32,
    vp: (f32, f32),
    ctx: &mut PdfRenderCtx,
) {
    if !poly.contours.is_empty() {
        let gs = ctx.gs_name_for(poly.color.a);
        content.save_state();
        content.set_parameters(Name(gs.as_bytes()));
        emit_poly_contours(content, &poly.contours, poly.color, ox, oy);
        content.restore_state();
        return;
    }
    if poly.tris.is_empty() {
        return;
    }
    let gs = ctx.gs_name_for(poly.color.a);
    if poly.color.a >= 1.0 {
        content.save_state();
        content.set_parameters(Name(gs.as_bytes()));
        emit_solid_poly_tris(content, &poly.tris, poly.color, ox, oy, ctx.anti_seam_bevel_pt);
        content.restore_state();
        return;
    }
    let mut x_content = Content::new();
    emit_solid_poly_tris(&mut x_content, &poly.tris, poly.color, 0.0, 0.0, ctx.anti_seam_bevel_pt);
    let bbox = Rect::new(0.0, 0.0, vp.0, vp.1);
    let x_name = ctx.register_xobject(bbox, x_content.finish(), Vec::new());

    content.save_state();
    content.set_parameters(Name(gs.as_bytes()));
    content.transform([1.0, 0.0, 0.0, 1.0, ox, oy]);
    content.x_object(Name(x_name.as_bytes()));
    content.restore_state();
}

fn clip_vertices(c: &ClipContour2D, grid: &PathGrid) -> Vec<DVec2> {
    let mut pts: Vec<_> = c.points.iter().map(|&p| grid.point(p)).collect();
    pts.dedup();
    if pts.first() == pts.last() {
        pts.pop();
    }
    if pts.len() < 3 {
        return Vec::new();
    }
    let n = pts.len();
    (0..n)
        .filter_map(|i| {
            let p = pts[i];
            let u = p - pts[(i + n - 1) % n];
            let v = pts[(i + 1) % n] - p;
            // Remove collinear stops only within the rounding error of the grid.
            (u.dot(v) <= 0. || u.perp_dot(v).abs() > 0.5 * (u + v).length()).then_some(p)
        })
        .collect()
}

pub(super) fn emit_clip_contours_pdf(content: &mut Content, contours: &[ClipContour2D], ox: f32, oy: f32) {
    let grid = PathGrid::begin(content, ox, oy);
    let mut has_path = false;
    for contour in contours {
        let pts = clip_vertices(contour, &grid);
        if pts.len() < 3 {
            continue;
        }
        content.move_to(pts[0].x as f32, pts[0].y as f32);
        for p in &pts[1..] {
            content.line_to(p.x as f32, p.y as f32);
        }
        content.close_path();
        has_path = true;
    }
    // A collapsed clip must have empty coverage, never expose a neighbouring tile.
    if !has_path {
        content.rect(0., 0., 0., 0.);
    }
    content.clip_even_odd();
    content.end_path();
    PathGrid::end(content);
}

#[derive(Clone, Copy)]
pub(super) struct PdfPanelFrame {
    pub ox: f32,
    pub oy: f32,
    pub vp: (f32, f32),
}

fn paint_region(content: &mut Content, name: Name<'_>, x: f32) {
    content.save_state();
    content.transform([1., 0., 0., 1., x, 0.]);
    content.shading(name);
    content.restore_state();
}

fn draw_gouraud_layer(
    content: &mut Content,
    layer: GouraudLayer,
    offset: (f32, f32),
    ctx: &mut PdfRenderCtx,
    form: Option<&mut Vec<(String, Ref)>>,
) {
    let (ox, oy) = offset;
    let (data, stride) = encode_gouraud_stream_bits(&layer, DVec2::new(f64::from(ox), f64::from(oy)), ctx.coord_bits);
    let sh = ctx.register_shading(data, form.is_none());
    let name = Name(sh.0.as_bytes());
    content.save_state();
    emit_clip_contours_pdf(content, &layer.clip, ox, oy);
    // Replay the regions in reverse to make one continuous undercoat.
    // Region zero is already on top. Each sibling has its own clip.
    for k in (0..layer.regions.len()).rev() {
        paint_region(content, name, -(k as f32) * stride);
    }
    for (k, mesh) in layer.regions.iter().enumerate().skip(1) {
        content.save_state();
        emit_clip_contours_pdf(content, &mesh.clip, ox, oy);
        paint_region(content, name, -(k as f32) * stride);
        content.restore_state();
    }
    content.restore_state();
    if let Some(refs) = form {
        refs.push(sh);
    }
}

fn shading_layers(tris: &[ProjectedTri2D], per_facet: bool, ctx: &mut PdfRenderCtx) -> Vec<GouraudLayer> {
    match gouraud_layers(tris, per_facet) {
        Ok(layers) => layers,
        Err(e) => {
            ctx.failure.get_or_insert_with(|| super::PdfError("PDF_SHADING", e.to_string()));
            Vec::new()
        }
    }
}

pub(super) fn emit_gouraud(
    content: &mut Content,
    tris: &[ProjectedTri2D],
    alpha: f32,
    mode: TransparencyMode,
    frame: PdfPanelFrame,
    ctx: &mut PdfRenderCtx,
) {
    let PdfPanelFrame { ox, oy, vp } = frame;
    let gs = ctx.gs_name_for(alpha);
    content.save_state();
    content.set_parameters(Name(gs.as_bytes()));
    let per_facet = mode == TransparencyMode::PerFacet && alpha < 1.;
    if alpha < 1. {
        content.transform([1., 0., 0., 1., ox, oy]);
    }
    for layer in shading_layers(tris, per_facet, ctx) {
        if alpha >= 1. {
            draw_gouraud_layer(content, layer, (ox, oy), ctx, None);
            continue;
        }
        // Apply opacity to the complete surface, including the base, once.
        let mut form = Content::new();
        let mut refs = Vec::new();
        draw_gouraud_layer(&mut form, layer, (0., 0.), ctx, Some(&mut refs));
        let name = ctx.register_xobject(Rect::new(0., 0., vp.0, vp.1), form.finish(), refs);
        content.x_object(Name(name.as_bytes()));
    }
    content.restore_state();
}

pub(super) fn emit_sheet_tris(
    page_content: &mut Content,
    mesh: &ProjectedMesh2D,
    tris: &[ProjectedTri2D],
    frame: PdfPanelFrame,
    ctx: &mut PdfRenderCtx,
) {
    if tris.is_empty() {
        return;
    }
    let PdfPanelFrame { ox, oy, vp } = frame;
    let mat = &mesh.material;
    let alpha = mat.base_color.a;
    if mat.shading == ShadingMode::Gouraud || (mat.transparency == TransparencyMode::PerFacet && alpha < 1.0) {
        emit_gouraud(page_content, tris, alpha, mat.transparency, frame, ctx);
        return;
    }

    let is_opaque = alpha >= 1.0;
    let gs = ctx.gs_name_for(alpha);
    if mat.transparency == TransparencyMode::PerSheetGroup && !is_opaque {
        let mut x_content = Content::new();
        let underpaint = ctx.anti_seam_bevel_pt > 0.0;
        let bevel = if mat.mesh_edge.is_none() { ctx.anti_seam_bevel_pt } else { 0.0 };
        let mut refs = Vec::new();
        draw_triangles_stream(&mut x_content, tris, (0., 0.), underpaint, bevel, ctx, Some(&mut refs));
        let bbox = Rect::new(0.0, 0.0, vp.0, vp.1);
        let x_name = ctx.register_xobject(bbox, x_content.finish(), refs);

        page_content.save_state();
        page_content.set_parameters(Name(gs.as_bytes()));
        page_content.transform([1.0, 0.0, 0.0, 1.0, ox, oy]);
        page_content.x_object(Name(x_name.as_bytes()));
        page_content.restore_state();
        return;
    }

    let underpaint = is_opaque && ctx.anti_seam_bevel_pt > 0.0;
    let bevel = if is_opaque && mat.mesh_edge.is_none() { ctx.anti_seam_bevel_pt } else { 0.0 };
    page_content.save_state();
    page_content.set_parameters(Name(gs.as_bytes()));
    draw_triangles_stream(page_content, tris, (ox, oy), underpaint, bevel, ctx, None);
    page_content.restore_state();
}

pub(super) fn draw_colored_curve_segment(
    content: &mut Content,
    seg: &mathdraw_core::CurveSegment2D,
    cols: &[ColorRgba],
    style: &StrokeStyle,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    content.save_state();
    let gs = ctx.gs_name_for(style.color.a);
    content.set_parameters(Name(gs.as_bytes()));
    let grid = PathGrid::begin(content, ox, oy);
    let mut active_cap = None;
    crate::colored::spans(seg, cols, style, |points, pen, offset| {
        if active_cap != Some(pen.line_cap) {
            apply_line_geometry(content, pen, PathGrid::SCALE);
            active_cap = Some(pen.line_cap);
        }
        if !pen.dash_pt.is_empty() {
            dash_pattern(content, pen, offset, PathGrid::SCALE);
        }
        let c = pen.color;
        content.set_stroke_rgb(c.r, c.g, c.b);
        grid.polyline(content, points);
        content.stroke();
    });
    content.restore_state();
}

pub(super) fn whole_object(mesh: &ProjectedMesh2D, vp: (f32, f32), ctx: &mut PdfRenderCtx) -> String {
    let mut content = Content::new();
    let mut refs = Vec::new();
    for tris in [&mesh.back_tris, &mesh.front_tris] {
        if tris.is_empty() {
            continue;
        }
        if mesh.material.shading == ShadingMode::Gouraud {
            for layer in shading_layers(tris, false, ctx) {
                draw_gouraud_layer(&mut content, layer, (0., 0.), ctx, Some(&mut refs));
            }
        } else {
            let underpaint = ctx.anti_seam_bevel_pt > 0.0;
            let bevel = if mesh.material.mesh_edge.is_none() { ctx.anti_seam_bevel_pt } else { 0.0 };
            draw_triangles_stream(&mut content, tris, (0., 0.), underpaint, bevel, ctx, Some(&mut refs));
        }
    }
    ctx.register_xobject(Rect::new(0., 0., vp.0, vp.1), content.finish(), refs)
}

pub(super) fn draw_wrapped_raster_stream(
    content: &mut Content,
    wr: &ProjectedRaster2D,
    ox: f32,
    oy: f32,
    ctx: &mut PdfRenderCtx,
) {
    if wr.clip_rings.is_empty() || wr.width == 0 || wr.height == 0 {
        return;
    }
    let img_name = ctx.register_image(wr.width, wr.height, &wr.rgb, &wr.alpha, wr.interpolate);
    let bw = (wr.bbox_max.x - wr.bbox_min.x) as f32;
    let bh = (wr.bbox_max.y - wr.bbox_min.y) as f32;
    if bw <= ScreenTolerancePt::PDF_RASTER_MIN_PT || bh <= ScreenTolerancePt::PDF_RASTER_MIN_PT {
        return;
    }
    content.save_state();
    let grid = PathGrid::begin(content, ox, oy);
    for ring in &wr.clip_rings {
        if ring.len() < 3 {
            continue;
        }
        grid.polyline(content, ring);
        content.close_path();
    }
    content.clip_nonzero();
    content.end_path();
    PathGrid::end(content);
    content.transform([bw, 0.0, 0.0, bh, ox + wr.bbox_min.x as f32, oy + wr.bbox_min.y as f32]);
    content.x_object(Name(img_name.as_bytes()));
    content.restore_state();
}
