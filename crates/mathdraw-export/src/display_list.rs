//! Lower ordered panel ink to a page-space display sink.

use mathdraw_core::clip_contour::ClipContour2D;
use mathdraw_core::scene::{ProjectedPoly2D, ProjectedTri2D};
use mathdraw_core::{
    flatten_cmd_to_pdf_ops, ColorRgba, FillRule, Ink, LineCap, LineJoin, Paint, PathCmd, ProjectedRaster2D,
    StampContent, StrokeStyle, VectorShape2D,
};

use crate::ViewportPanel;

/// Fill rule for 2D paths and clip regions.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum DisplayFillRule {
    NonZero = 0,
    EvenOdd = 1,
}

/// Flattened 2D path command in top-left-origin page coordinates (points, +y downward).
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum DisplayPathCmd {
    MoveTo(f64, f64),
    LineTo(f64, f64),
    CubicTo(f64, f64, f64, f64, f64, f64),
    Close,
}

/// High-precision 2D triangle with straight sRGB RGBA at each corner.
#[derive(Clone, Copy, Debug)]
pub struct DisplayTri {
    pub p: [[f64; 2]; 3],
    pub colors: [ColorRgba; 3],
}

/// Normalized stroke style (excluding per-draw dash phase).
#[derive(Clone, Debug)]
pub struct DisplayStroke {
    pub color: ColorRgba,
    pub width_pt: f32,
    pub hairline: bool,
    pub line_cap: LineCap,
    pub line_join: LineJoin,
    pub miter_limit: f32,
    pub dash_pt: Vec<f32>,
}

impl DisplayStroke {
    pub fn from_style(style: &StrokeStyle) -> Self {
        Self {
            color: style.color,
            width_pt: style.width_pt,
            hairline: style.width_pt == 0.0,
            line_cap: style.line_cap,
            line_join: style.line_join,
            miter_limit: style.miter_limit,
            dash_pt: style.dash_pt.clone(),
        }
    }
}

/// Raster draw event with straight RGBA8 source pixels and optional local clip path.
#[derive(Clone, Debug)]
pub struct DisplayRaster<'a> {
    pub raster: &'a ProjectedRaster2D,
    /// Affine transform `[a, b, c, d, e, f]` mapping unit square `[0,1]x[0,1]` to page pt.
    pub affine: [f32; 6],
    pub opacity: f32,
    pub clip_path: Option<Vec<DisplayPathCmd>>,
    pub source_label: &'static str,
}

/// Resolved page descriptor including full page bounds, page background, and placed panels.
pub struct ResolvedPage<'a> {
    pub width_pt: f32,
    pub height_pt: f32,
    pub background: ColorRgba,
    pub panels: &'a [ViewportPanel<'a>],
}

/// Visitor sink receiving ordered high-precision 2D draw events.
pub trait DisplaySink {
    type Error;

    fn push_clip(&mut self, rule: DisplayFillRule, path: &[DisplayPathCmd]) -> Result<(), Self::Error>;
    fn pop_clip(&mut self) -> Result<(), Self::Error>;
    fn push_group(&mut self, opacity: f32) -> Result<(), Self::Error>;
    fn pop_group(&mut self) -> Result<(), Self::Error>;
    fn tri_batch(&mut self, tris: &[DisplayTri]) -> Result<(), Self::Error>;
    fn path_fill(
        &mut self,
        rule: DisplayFillRule,
        color: ColorRgba,
        path: &[DisplayPathCmd],
    ) -> Result<(), Self::Error>;
    fn path_stroke(
        &mut self,
        style: &DisplayStroke,
        dash_offset_pt: f32,
        path: &[DisplayPathCmd],
    ) -> Result<(), Self::Error>;
    fn polyline_batch(
        &mut self,
        style: &DisplayStroke,
        dash_offset_pt: f32,
        lines: &[Vec<[f64; 2]>],
    ) -> Result<(), Self::Error>;
    fn draw_raster(&mut self, raster: DisplayRaster<'_>) -> Result<(), Self::Error>;
}

/// Owned event enum for test recording and inspection.
#[derive(Clone, Debug)]
pub enum RecordedOp {
    PushClip(DisplayFillRule, Vec<DisplayPathCmd>),
    PopClip,
    PushGroup(f32),
    PopGroup,
    TriBatch(Vec<DisplayTri>),
    PathFill(DisplayFillRule, ColorRgba, Vec<DisplayPathCmd>),
    PathStroke(DisplayStroke, f32, Vec<DisplayPathCmd>),
    PolylineBatch(DisplayStroke, f32, Vec<Vec<[f64; 2]>>),
    DrawRaster {
        width: u32,
        height: u32,
        interpolate: bool,
        affine: [f32; 6],
        opacity: f32,
        has_clip: bool,
        source_label: &'static str,
    },
}

/// Test sink that collects emitted `RecordedOp`s in exact draw order.
#[derive(Default, Debug)]
pub struct RecordingSink {
    pub ops: Vec<RecordedOp>,
}

impl DisplaySink for RecordingSink {
    type Error = std::convert::Infallible;

    fn push_clip(&mut self, rule: DisplayFillRule, path: &[DisplayPathCmd]) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PushClip(rule, path.to_vec()));
        Ok(())
    }

    fn pop_clip(&mut self) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PopClip);
        Ok(())
    }

    fn push_group(&mut self, opacity: f32) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PushGroup(opacity));
        Ok(())
    }

    fn pop_group(&mut self) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PopGroup);
        Ok(())
    }

    fn tri_batch(&mut self, tris: &[DisplayTri]) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::TriBatch(tris.to_vec()));
        Ok(())
    }

    fn path_fill(
        &mut self,
        rule: DisplayFillRule,
        color: ColorRgba,
        path: &[DisplayPathCmd],
    ) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PathFill(rule, color, path.to_vec()));
        Ok(())
    }

    fn path_stroke(
        &mut self,
        style: &DisplayStroke,
        dash_offset_pt: f32,
        path: &[DisplayPathCmd],
    ) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PathStroke(style.clone(), dash_offset_pt, path.to_vec()));
        Ok(())
    }

    fn polyline_batch(
        &mut self,
        style: &DisplayStroke,
        dash_offset_pt: f32,
        lines: &[Vec<[f64; 2]>],
    ) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::PolylineBatch(style.clone(), dash_offset_pt, lines.to_vec()));
        Ok(())
    }

    fn draw_raster(&mut self, r: DisplayRaster<'_>) -> Result<(), Self::Error> {
        self.ops.push(RecordedOp::DrawRaster {
            width: r.raster.width,
            height: r.raster.height,
            interpolate: r.raster.interpolate,
            affine: r.affine,
            opacity: r.opacity,
            has_clip: r.clip_path.is_some(),
            source_label: r.source_label,
        });
        Ok(())
    }
}

#[derive(Clone, Copy)]
struct PanelTransform {
    ox: f64,
    oy: f64,
    page_h: f64,
}

impl PanelTransform {
    #[inline]
    fn pt(self, x: f64, y: f64) -> [f64; 2] {
        [self.ox + x, self.page_h - (self.oy + y)]
    }
}

fn rect_path(x: f64, y: f64, w: f64, h: f64) -> Vec<DisplayPathCmd> {
    vec![
        DisplayPathCmd::MoveTo(x, y),
        DisplayPathCmd::LineTo(x + w, y),
        DisplayPathCmd::LineTo(x + w, y + h),
        DisplayPathCmd::LineTo(x, y + h),
        DisplayPathCmd::Close,
    ]
}

fn clip_contours_to_path(contours: &[ClipContour2D], xf: PanelTransform) -> Vec<DisplayPathCmd> {
    let mut cmds = Vec::new();
    for contour in contours {
        if contour.points.len() < 3 {
            continue;
        }
        let p0 = xf.pt(contour.points[0].x, contour.points[0].y);
        cmds.push(DisplayPathCmd::MoveTo(p0[0], p0[1]));
        for &pt in &contour.points[1..] {
            let p = xf.pt(pt.x, pt.y);
            cmds.push(DisplayPathCmd::LineTo(p[0], p[1]));
        }
        cmds.push(DisplayPathCmd::Close);
    }
    cmds
}

fn rings_to_path(rings: &[Vec<glam::DVec2>], xf: PanelTransform) -> Vec<DisplayPathCmd> {
    let mut cmds = Vec::new();
    for ring in rings.iter().filter(|r| r.len() >= 3) {
        let p0 = xf.pt(ring[0].x, ring[0].y);
        cmds.push(DisplayPathCmd::MoveTo(p0[0], p0[1]));
        for &pt in &ring[1..] {
            let p = xf.pt(pt.x, pt.y);
            cmds.push(DisplayPathCmd::LineTo(p[0], p[1]));
        }
        cmds.push(DisplayPathCmd::Close);
    }
    cmds
}

fn path_cmds_flipped(cmds: &[PathCmd], xf: PanelTransform) -> Vec<DisplayPathCmd> {
    let flat = flatten_cmd_to_pdf_ops(cmds);
    let mut out = Vec::with_capacity(flat.len());
    for cmd in flat {
        match cmd {
            PathCmd::MoveTo { x, y } => {
                let p = xf.pt(x, y);
                out.push(DisplayPathCmd::MoveTo(p[0], p[1]));
            }
            PathCmd::LineTo { x, y } => {
                let p = xf.pt(x, y);
                out.push(DisplayPathCmd::LineTo(p[0], p[1]));
            }
            PathCmd::CubicTo { x1, y1, x2, y2, x, y } => {
                let p1 = xf.pt(x1, y1);
                let p2 = xf.pt(x2, y2);
                let p3 = xf.pt(x, y);
                out.push(DisplayPathCmd::CubicTo(p1[0], p1[1], p2[0], p2[1], p3[0], p3[1]));
            }
            PathCmd::Close => out.push(DisplayPathCmd::Close),
            PathCmd::QuadTo { .. } | PathCmd::ArcTo { .. } => {}
        }
    }
    out
}

/// Lowers a resolved page (with full page dimensions, background, and panels) into `sink`
/// in exact SVG-reference draw order.
pub fn lower_page_to_sink<S: DisplaySink>(page: &ResolvedPage<'_>, sink: &mut S) -> Result<(), S::Error> {
    let page_w = f64::from(page.width_pt);
    let page_h = f64::from(page.height_pt);
    if page.background.a > 0.0 {
        let bg_rect = rect_path(0.0, 0.0, page_w, page_h);
        sink.path_fill(DisplayFillRule::NonZero, page.background, &bg_rect)?;
    }
    for panel in page.panels {
        lower_panel(panel, page_h, sink)?;
    }
    Ok(())
}

fn lower_panel<S: DisplaySink>(panel: &ViewportPanel<'_>, page_h: f64, sink: &mut S) -> Result<(), S::Error> {
    let xf = PanelTransform { ox: f64::from(panel.offset_x_pt), oy: f64::from(panel.offset_y_pt), page_h };
    let (vp_w, vp_h) = panel.scene.viewport_pt;
    let y_top = page_h - (xf.oy + vp_h);
    let vp_rect = rect_path(xf.ox, y_top, vp_w, vp_h);

    for layer in &panel.scene.layers {
        lower_items(&layer.surround, None, xf, sink)?;
        sink.push_clip(DisplayFillRule::NonZero, &vp_rect)?;
        lower_items(&layer.paint, None, xf, sink)?;
        sink.pop_clip()?;
    }
    Ok(())
}

fn lower_triangles<S: DisplaySink>(
    tris: &[ProjectedTri2D],
    alpha: Option<f32>,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    let batch: Vec<_> = tris
        .iter()
        .map(|tri| DisplayTri {
            p: tri.p.map(|p| xf.pt(p.x, p.y)),
            colors: tri.vertex_colors.map(|color| ColorRgba { a: alpha.unwrap_or(color.a), ..color }),
        })
        .collect();
    if !batch.is_empty() {
        sink.tri_batch(&batch)?;
    }
    Ok(())
}

fn lower_chained_beziers<S: DisplaySink>(
    beziers: &mathdraw_core::silhouette::SilhouettePaths,
    style: &StrokeStyle,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    if beziers.is_empty() {
        return Ok(());
    }
    let mut cmds = Vec::new();
    for run in beziers.runs() {
        let p0 = xf.pt(run[0].p0.x, run[0].p0.y);
        cmds.push(DisplayPathCmd::MoveTo(p0[0], p0[1]));
        for b in run {
            let p1 = xf.pt(b.p1.x, b.p1.y);
            let p2 = xf.pt(b.p2.x, b.p2.y);
            let p3 = xf.pt(b.p3.x, b.p3.y);
            cmds.push(DisplayPathCmd::CubicTo(p1[0], p1[1], p2[0], p2[1], p3[0], p3[1]));
        }
    }
    if !cmds.is_empty() {
        let st = DisplayStroke::from_style(style);
        sink.path_stroke(&st, 0.0, &cmds)?;
    }
    Ok(())
}

fn lower_wrapped_polys<S: DisplaySink>(
    polys: &[ProjectedPoly2D],
    front_only: bool,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    for poly in polys.iter().filter(|p| p.front_facing == front_only && (!p.contours.is_empty() || !p.tris.is_empty()))
    {
        if !poly.contours.is_empty() {
            let path = rings_to_path(&poly.contours, xf);
            if !path.is_empty() {
                sink.path_fill(DisplayFillRule::EvenOdd, poly.color, &path)?;
            }
            continue;
        }
        let grouped = poly.color.a < 1.0;
        if grouped {
            sink.push_group(poly.color.a)?;
        }
        let tri_col = ColorRgba { a: if grouped { 1.0 } else { poly.color.a }, ..poly.color };
        let batch: Vec<DisplayTri> = poly
            .tris
            .iter()
            .map(|t| DisplayTri {
                p: [xf.pt(t[0].x, t[0].y), xf.pt(t[1].x, t[1].y), xf.pt(t[2].x, t[2].y)],
                colors: [tri_col; 3],
            })
            .collect();
        sink.tri_batch(&batch)?;
        if grouped {
            sink.pop_group()?;
        }
    }
    Ok(())
}

fn lower_curve<S: DisplaySink>(
    curve: &mathdraw_core::scene::ProjectedCurve2D,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    let style = &curve.visible_stroke;
    let clip_path = clip_contours_to_path(&curve.visible_clip, xf);
    let has_clip = !clip_path.is_empty();
    if has_clip {
        sink.push_clip(DisplayFillRule::EvenOdd, &clip_path)?;
    }

    for seg in curve.segments.iter().filter(|s| s.visible) {
        if let Some(cols) = &seg.colors {
            let mut span_err: Option<S::Error> = None;
            crate::colored::spans(seg, cols, style, |points, pen, offset| {
                if span_err.is_some() || points.len() < 2 {
                    return;
                }
                let phase = if pen.dash_pt.is_empty() { 0.0 } else { pen.dash_phase(offset) };
                let st = DisplayStroke::from_style(pen);
                let line: Vec<[f64; 2]> = points.iter().map(|p| xf.pt(p.x, p.y)).collect();
                if let Err(e) = sink.polyline_batch(&st, phase, &[line]) {
                    span_err = Some(e);
                }
            });
            if let Some(e) = span_err {
                return Err(e);
            }
        } else if seg.points.len() >= 2 {
            let phase = if style.dash_pt.is_empty() { 0.0 } else { style.dash_phase(seg.dash_offset_pt) };
            let st = DisplayStroke::from_style(style);
            let line: Vec<[f64; 2]> = seg.points.iter().map(|p| xf.pt(p.x, p.y)).collect();
            sink.polyline_batch(&st, phase, &[line])?;
        }
    }

    if has_clip {
        sink.pop_clip()?;
    }
    Ok(())
}

fn lower_wrapped_raster<S: DisplaySink>(
    wr: &ProjectedRaster2D,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    if wr.clip_rings.is_empty() || wr.width == 0 || wr.height == 0 {
        return Ok(());
    }
    let clip_path = rings_to_path(&wr.clip_rings, xf);
    if clip_path.is_empty() {
        return Ok(());
    }
    let x = (xf.ox + wr.bbox_min.x) as f32;
    let w = (wr.bbox_max.x - wr.bbox_min.x) as f32;
    let h = (wr.bbox_max.y - wr.bbox_min.y) as f32;
    let y = (xf.page_h - (xf.oy + wr.bbox_max.y)) as f32;
    sink.draw_raster(DisplayRaster {
        raster: wr,
        affine: [w, 0.0, 0.0, h, x, y],
        opacity: 1.0,
        clip_path: Some(clip_path),
        source_label: "wrapped_raster",
    })
}

fn map_fill_rule(rule: FillRule) -> DisplayFillRule {
    match rule {
        FillRule::NonZero => DisplayFillRule::NonZero,
        FillRule::EvenOdd => DisplayFillRule::EvenOdd,
    }
}

fn lower_items<S: DisplaySink>(
    items: &[Paint],
    clip: Option<&[DisplayPathCmd]>,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    for p in items.iter().filter(|p| p.visible()) {
        if p.opacity < 1. {
            sink.push_group(p.opacity)?;
        }
        lower_ink(&p.ink, clip, xf, sink)?;
        if p.opacity < 1. {
            sink.pop_group()?;
        }
    }
    Ok(())
}

fn lower_ink<S: DisplaySink>(
    node: &Ink,
    clip_path: Option<&[DisplayPathCmd]>,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    match node {
        Ink::Group(group) => {
            let clip = group.clip.as_deref().map(|path| path_cmds_flipped(path, xf));
            if let Some(cmds) = &clip {
                sink.push_clip(map_fill_rule(group.rule), cmds)?;
            }
            lower_items(&group.items, clip.as_deref(), xf, sink)?;
            if clip.is_some() {
                sink.pop_clip()?;
            }
            Ok(())
        }
        Ink::Surface(sheet) => lower_triangles(sheet.triangles(), Some(sheet.alpha()), xf, sink),
        Ink::Edges(sheet) => {
            let Some(edge) = &sheet.mesh.material.mesh_edge else { return Ok(()) };
            let lines: Vec<_> = sheet.edges().iter().map(|e| vec![xf.pt(e.a.x, e.a.y), xf.pt(e.b.x, e.b.y)]).collect();
            sink.polyline_batch(&DisplayStroke::from_style(edge.style()), 0., &lines)
        }
        Ink::Polys(ps) => lower_wrapped_polys(ps, ps[0].front_facing, xf, sink),
        Ink::Raster(r) => lower_wrapped_raster(r, xf, sink),
        Ink::Curve(c) => lower_curve(c, xf, sink),
        Ink::Outline(o) => lower_chained_beziers(&o.paths, &o.stroke, xf, sink),
        Ink::Triangles(tris) => lower_triangles(tris, None, xf, sink),
        Ink::Path(item) => lower_path(item, xf, sink),
        Ink::Bands(bands) => bands.iter().try_for_each(|b| lower_path(&b.path, xf, sink)),
        Ink::Stamp(stamp) => match &stamp.content {
            StampContent::Vector(shapes) => lower_vector_shapes(stamp.rect, shapes, xf, sink),
            StampContent::Text(text) => lower_text_asset(stamp.rect, text, xf, sink),
            StampContent::Raster(r) => lower_overlay_raster(stamp.rect, r, clip_path, xf, sink),
        },
    }
}

fn lower_path<S: DisplaySink>(
    item: &mathdraw_core::Path2DItem,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    if item.cmds.is_empty() {
        return Ok(());
    }
    let cmds = path_cmds_flipped(&item.cmds, xf);
    if cmds.is_empty() {
        return Ok(());
    }
    if let Some(fill) = item.fill {
        sink.path_fill(map_fill_rule(item.fill_rule), fill, &cmds)?;
    }
    if let Some(ref stroke) = item.stroke {
        let st = DisplayStroke::from_style(stroke);
        sink.path_stroke(&st, item.dash_offset_pt, &cmds)?;
    }
    Ok(())
}

fn lower_overlay_raster<S: DisplaySink>(
    rect: [f64; 4],
    r: &mathdraw_core::ProjectedRaster2D,
    clip_path: Option<&[DisplayPathCmd]>,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    if r.width == 0 || r.height == 0 {
        return Ok(());
    }
    let [x, y, w, h] = rect;
    let tx = (xf.ox + x) as f32;
    let ty = (xf.page_h - xf.oy - y - h) as f32;
    let has_clip = clip_path.is_some_and(|cp| !cp.is_empty());
    if let Some(cp) = clip_path.filter(|cp| !cp.is_empty()) {
        sink.push_clip(DisplayFillRule::EvenOdd, cp)?;
    }
    sink.draw_raster(DisplayRaster {
        raster: r,
        affine: [w as f32, 0.0, 0.0, h as f32, tx, ty],
        opacity: 1.0,
        clip_path: None,
        source_label: "overlay_raster",
    })?;
    if has_clip {
        sink.pop_clip()?;
    }
    Ok(())
}

fn lower_text_asset<S: DisplaySink>(
    rect: [f64; 4],
    text: &mathdraw_core::text::TextAsset,
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    let paths = text.paths(rect).expect("validated run and snapshot");
    for path in paths {
        if path.is_empty() {
            continue;
        }
        let cmds = path_cmds_flipped(&path, xf);
        if !cmds.is_empty() {
            sink.path_fill(DisplayFillRule::NonZero, text.color, &cmds)?;
        }
    }
    Ok(())
}

fn lower_vector_shapes<S: DisplaySink>(
    [x, y, w, h]: [f64; 4],
    shapes: &[VectorShape2D],
    xf: PanelTransform,
    sink: &mut S,
) -> Result<(), S::Error> {
    for shape in shapes {
        if shape.exterior.len() < 3 {
            continue;
        }
        let Some(fill) = shape.fill else {
            continue;
        };
        let mut cmds = Vec::new();
        let mut push_ring = |ring: &[[f64; 2]]| {
            if ring.len() < 3 {
                return;
            }
            let p0 = xf.pt(x + ring[0][0] * w, y + ring[0][1] * h);
            cmds.push(DisplayPathCmd::MoveTo(p0[0], p0[1]));
            for p in &ring[1..] {
                let pt = xf.pt(x + p[0] * w, y + p[1] * h);
                cmds.push(DisplayPathCmd::LineTo(pt[0], pt[1]));
            }
            cmds.push(DisplayPathCmd::Close);
        };
        push_ring(&shape.exterior);
        for hole in &shape.holes {
            push_ring(hole);
        }
        if !cmds.is_empty() {
            sink.path_fill(DisplayFillRule::EvenOdd, fill, &cmds)?;
        }
    }
    Ok(())
}
