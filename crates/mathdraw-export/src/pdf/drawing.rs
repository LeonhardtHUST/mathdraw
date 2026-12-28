use glam::DVec2;
use mathdraw_core::clip_contour::{gouraud_layers, ClipContour2D, GouraudLayer, GouraudPaint};
use mathdraw_core::scene::{ProjectedEdge2D, ProjectedMesh2D, ProjectedTri2D};
use mathdraw_core::{
    ColorRgba, LineCap, LineJoin, ProjectedRaster2D, ScreenTolerancePt, ShadingMode, StrokeStyle, TransparencyMode,
};
use pdf_writer::types::{LineCapStyle, LineJoinStyle};
use pdf_writer::{Content, Name, Rect};

use super::mesh_shading::{encode_flat_stream_bits, encode_gouraud_stream_bits};
use super::resources::{FormKind, PdfRenderCtx};

/// Underpaint adjacent facets in a single mesh so subpixel antialiasing
/// blends with the local surface color. Apply transparency only outside the form.
fn draw_triangles_stream(
    content: &mut Content,
    tris: &[ProjectedTri2D],
    offset: (f32, f32),
    underpaint: bool,
    bevel_pt: f32,
    ctx: &mut PdfRenderCtx,
) {
    let (ox, oy) = offset;
    if underpaint && tris.len() > 1 {
        let data = encode_flat_stream_bits(tris, ox as f64, oy as f64, ctx.coord_bits);
        content.shading(Name(ctx.register_shading(data).as_bytes()));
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

// Clips and strokes must agree on the same physical coordinates.
pub(super) struct PathGrid {
    offset: DVec2,
    scale: f32,
}

impl PathGrid {
    pub(super) fn begin(content: &mut Content, ox: f32, oy: f32) -> Self {
        let scale = ScreenTolerancePt::PDF_PATH_GRID_PER_PT as f32;
        let unit = scale.recip();
        content.transform([unit, 0., 0., unit, 0., 0.]);
        Self { offset: DVec2::new(f64::from(ox), f64::from(oy)), scale }
    }

    fn end(self, content: &mut Content) {
        content.transform([self.scale, 0., 0., self.scale, 0., 0.]);
    }

    fn stroke(content: &mut Content, ox: f32, oy: f32, style: &StrokeStyle, gs: &str) -> Self {
        content.save_state();
        content.set_parameters(Name(gs.as_bytes()));
        let grid = Self::begin(content, ox, oy);
        apply_pen(content, style, grid.scale);
        grid
    }

    pub(super) fn point(&self, p: DVec2) -> DVec2 {
        ((p + self.offset) * f64::from(self.scale)).round()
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
            dash_pattern(content, style, seg.dash_offset_pt, grid.scale);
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
    let bbox = Rect::new(0.0, 0.0, vp.0, vp.1);
    let x_name = ctx.form(bbox, FormKind::Isolated, |group, ctx| {
        emit_solid_poly_tris(group, &poly.tris, poly.color, 0.0, 0.0, ctx.anti_seam_bevel_pt);
    });

    content.save_state();
    content.set_parameters(Name(gs.as_bytes()));
    content.transform([1.0, 0.0, 0.0, 1.0, ox, oy]);
    content.x_object(Name(x_name.as_bytes()));
    content.restore_state();
}

fn clip_vertices(c: &ClipContour2D, grid: &PathGrid) -> Vec<DVec2> {
    let error = 0.5 / ScreenTolerancePt::PDF_PATH_GRID_PER_PT;
    let ring = mathdraw_core::geometry::polyline::simplify_ring(c.points.clone(), error);
    // A thin polygon can lie within half a grid step of its diagonal and
    // still span distinct grid cells. Only the grid determines collapse.
    let vertices = if ring.len() < 3 { &c.points } else { &ring };
    let mut points: Vec<_> = vertices.iter().map(|&p| grid.point(p)).collect();
    points.dedup();
    if points.first() == points.last() {
        points.pop();
    }
    if let [a, b, rest @ ..] = points.as_slice() {
        let delta = *b - *a;
        if rest.iter().all(|p| delta.perp_dot(*p - *a) == 0.) {
            points.clear();
        }
    }
    points
}

fn contour_path(content: &mut Content, contours: &[ClipContour2D], grid: &PathGrid) -> bool {
    let mut has_path = false;
    for contour in contours {
        let pts = clip_vertices(contour, grid);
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
    has_path
}

pub(super) fn emit_clip_contours_pdf(content: &mut Content, contours: &[ClipContour2D], ox: f32, oy: f32) -> bool {
    let grid = PathGrid::begin(content, ox, oy);
    let nonempty = contour_path(content, contours, &grid);
    if !nonempty {
        // A collapsed clip must have empty coverage for subsequent strokes too.
        content.rect(0., 0., 0., 0.);
    }
    content.clip_even_odd();
    content.end_path();
    grid.end(content);
    nonempty
}

#[derive(Clone, Copy)]
pub(super) struct PdfPanelFrame {
    pub ox: f32,
    pub oy: f32,
    pub vp: (f32, f32),
}

// A reader can allocate an isolated transparency buffer for the whole
// form. Include the edge support and round outwards in panel coordinates.
fn form_bounds(points: impl Iterator<Item = DVec2>, vp: (f32, f32), bevel: f32) -> Rect {
    let inf = DVec2::splat(f64::INFINITY);
    let (lo, hi) = points.fold((inf, -inf), |(lo, hi), p| (lo.min(p), hi.max(p)));
    let pad = ScreenTolerancePt::PAINT_OVERLAP_PT.max(f64::from(bevel));
    let view = DVec2::new(f64::from(vp.0), f64::from(vp.1));
    let a = (lo - pad).floor().clamp(DVec2::ZERO, view).as_vec2();
    let b = (hi + pad).ceil().clamp(DVec2::ZERO, view).as_vec2().max(a);
    Rect::new(a.x, a.y, b.x, b.y)
}

// The outer silhouette belongs to the layer, not to every shading inside
// it. Keep it outside the form so a reader can rasterize that mask once.
fn draw_gouraud_layer(
    content: &mut Content,
    layer: GouraudLayer,
    frame: PdfPanelFrame,
    kind: FormKind,
    ctx: &mut PdfRenderCtx,
) {
    let PdfPanelFrame { ox, oy, vp } = frame;
    let solid = matches!(layer.regions.as_slice(), [r] if matches!(r.paint, GouraudPaint::Solid(_)));
    content.save_state();
    if solid || emit_clip_contours_pdf(content, &layer.clip, ox, oy) {
        if kind == FormKind::Isolated || layer.regions.len() > 1 {
            let r = form_bounds(layer.clip.iter().flat_map(|ring| ring.points.iter().copied()), vp, 0.);
            let bbox = Rect::new(r.x1 + ox, r.y1 + oy, r.x2 + ox, r.y2 + oy);
            let name = ctx.form(bbox, kind, |form, ctx| paint_regions(form, layer, frame, ctx));
            content.x_object(Name(name.as_bytes()));
        } else {
            paint_regions(content, layer, frame, ctx);
        }
    }
    content.restore_state();
}

fn paint_regions(content: &mut Content, layer: GouraudLayer, frame: PdfPanelFrame, ctx: &mut PdfRenderCtx) {
    let PdfPanelFrame { ox, oy, .. } = frame;
    let origin = DVec2::new(f64::from(ox), f64::from(oy));
    let single = layer.regions.len() == 1;
    for (i, region) in layer.regions.into_iter().enumerate() {
        content.save_state();
        match region.paint {
            GouraudPaint::Solid(rgb) => {
                let grid = PathGrid::begin(content, ox, oy);
                let [r, g, b] = rgb.map(|v| f32::from(v) / 255.);
                content.set_fill_rgb(r, g, b);
                let rings = if single { &layer.clip } else { &region.clip };
                contour_path(content, rings, &grid);
                content.fill_even_odd();
            }
            GouraudPaint::Mesh(mesh) if i == 0 || emit_clip_contours_pdf(content, &region.clip, ox, oy) => {
                let data = encode_gouraud_stream_bits(&mesh, origin, ctx.coord_bits);
                content.shading(Name(ctx.register_shading(data).as_bytes()));
            }
            GouraudPaint::Mesh(_) => {}
        }
        content.restore_state();
    }
}

fn shading_layers(
    tris: &[ProjectedTri2D],
    per_facet: bool,
    vp: (f32, f32),
    ctx: &mut PdfRenderCtx,
) -> Vec<GouraudLayer> {
    let bounds = [DVec2::ZERO, DVec2::new(vp.0.into(), vp.1.into())];
    match gouraud_layers(tris, per_facet, bounds, ctx.max_visibility_memory_bytes) {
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
    let (frame, kind) = if alpha < 1. {
        content.transform([1., 0., 0., 1., ox, oy]);
        (PdfPanelFrame { ox: 0., oy: 0., vp }, FormKind::Isolated)
    } else {
        (frame, FormKind::Plain)
    };
    for layer in shading_layers(tris, per_facet, vp, ctx) {
        draw_gouraud_layer(content, layer, frame, kind, ctx);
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
        let underpaint = ctx.anti_seam_bevel_pt > 0.0;
        let bevel = if mat.mesh_edge.is_none() { ctx.anti_seam_bevel_pt } else { 0.0 };
        let bbox = form_bounds(tris.iter().flat_map(|t| t.p), vp, bevel);
        let x_name = ctx.form(bbox, FormKind::Isolated, |group, ctx| {
            draw_triangles_stream(group, tris, (0., 0.), underpaint, bevel, ctx);
        });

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
    draw_triangles_stream(page_content, tris, (ox, oy), underpaint, bevel, ctx);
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
            apply_line_geometry(content, pen, grid.scale);
            active_cap = Some(pen.line_cap);
        }
        if !pen.dash_pt.is_empty() {
            dash_pattern(content, pen, offset, grid.scale);
        }
        let c = pen.color;
        content.set_stroke_rgb(c.r, c.g, c.b);
        grid.polyline(content, points);
        content.stroke();
    });
    content.restore_state();
}

pub(super) fn whole_object(mesh: &ProjectedMesh2D, vp: (f32, f32), ctx: &mut PdfRenderCtx) -> String {
    let points = mesh.back_tris.iter().chain(&mesh.front_tris).flat_map(|t| t.p);
    let bbox = form_bounds(points, vp, ctx.anti_seam_bevel_pt);
    let frame = PdfPanelFrame { ox: 0., oy: 0., vp };
    ctx.form(bbox, FormKind::Isolated, |content, ctx| {
        for tris in [&mesh.back_tris, &mesh.front_tris] {
            if tris.is_empty() {
                continue;
            }
            if mesh.material.shading == ShadingMode::Gouraud {
                for layer in shading_layers(tris, false, vp, ctx) {
                    draw_gouraud_layer(content, layer, frame, FormKind::Plain, ctx);
                }
            } else {
                let underpaint = ctx.anti_seam_bevel_pt > 0.0;
                let bevel = if mesh.material.mesh_edge.is_none() { ctx.anti_seam_bevel_pt } else { 0.0 };
                draw_triangles_stream(content, tris, (0., 0.), underpaint, bevel, ctx);
            }
        }
    })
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
    grid.end(content);
    content.transform([bw, 0.0, 0.0, bh, ox + wr.bbox_min.x as f32, oy + wr.bbox_min.y as f32]);
    content.x_object(Name(img_name.as_bytes()));
    content.restore_state();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_ring_that_spans_one_grid_cell_keeps_its_four_corners() {
        let grid = PathGrid::begin(&mut Content::new(), 0., 0.);
        let ring = ClipContour2D {
            points: vec![DVec2::ZERO, DVec2::new(0.0004, 0.), DVec2::new(0.0004, 0.0003), DVec2::new(0., 0.0003)],
        };
        let vertices = clip_vertices(&ring, &grid);
        for p in [DVec2::ZERO, DVec2::X, DVec2::ONE, DVec2::Y] {
            assert!(vertices.contains(&p), "missing grid corner {p} in {vertices:?}");
        }
    }

    #[test]
    fn a_densely_sampled_circle_keeps_its_silhouette() {
        let grid = PathGrid::begin(&mut Content::new(), 0., 0.);
        let ring = ClipContour2D {
            points: (0..1024).map(|i| DVec2::from_angle(std::f64::consts::TAU * i as f64 / 1024.) * 8.).collect(),
        };
        // Every triple is nearly collinear at PDF precision. The complete
        // contour must still stay within the path grid of the original arc.
        let vertices = clip_vertices(&ring, &grid);
        assert!(vertices.len() >= 3);
        let radius = 8. * f64::from(grid.scale);
        for (a, b) in vertices.iter().zip(vertices.iter().cycle().skip(1)) {
            assert!((a.midpoint(*b).length() - radius).abs() <= 2.);
        }
    }
}
