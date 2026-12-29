//! The only payloads sent to a local pen function. Native geometry stays resident.
use super::{paths, selection::Site, Budget, Error, Form, Result};
use mathdraw_core::{
    region_bool, region_from_path, AssetFlattenSpec, Band, ColorRgba, Endpoint, FillRule, Ink, Path2DItem, PathCmd,
    ProfileRegion, Region2Data, RegionOp, Source, StrokeLimits, StrokeSpan, StrokeTrace,
};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct BandView {
    pub level: usize,
    pub levels: usize,
    pub range: [f64; 2],
    pub color: ColorRgba,
    pub rule: FillRule,
    pub regions: Vec<ProfileRegion>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", content = "data")]
pub enum Content {
    Path(Path2DItem),
    Band(BandView),
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PaintView {
    pub id: usize,
    pub panel: Vec<usize>,
    pub stack: Vec<usize>,
    pub source: Source,
    pub form: Form,
    pub stroke_id: u64,
    pub phase: f32,
    pub arc: [f64; 2],
    pub start: Endpoint,
    pub end: Endpoint,
    pub content: Content,
}

impl PaintView {
    pub fn path(&self) -> Option<&Path2DItem> {
        match &self.content {
            Content::Path(p) => Some(p),
            _ => None,
        }
    }
    pub fn band(&self) -> Option<&BandView> {
        match &self.content {
            Content::Band(b) => Some(b),
            _ => None,
        }
    }
}

// Fixed-width FNV-1a on source coordinates. Layout, handle numbers,
// thread order, paint layer and the selected pen are deliberately absent.
fn brush_id(src: &Source, chain: usize) -> u64 {
    use mathdraw_core::SourceNode::*;
    let (kind, index) = match src.node {
        Mesh(i) => (0, i),
        Curve(i) => (1, i),
        Wrapped(i) => (2, i),
        Marker(i) => (3, i),
        Label(i) => (4, i),
        Overlay(i) => (5, i),
        Panel => (6, 0),
    };
    let mut hash = 0xcbf29ce484222325u64;
    let coords = [kind, index, src.role as usize, chain, src.child.len()]
        .into_iter()
        .chain(src.child.iter().chain(&src.derived).copied());
    for n in coords {
        for byte in (n as u64).to_le_bytes() {
            hash = (hash ^ u64::from(byte)).wrapping_mul(0x100000001b3);
        }
    }
    hash
}

pub(super) struct Piece {
    pub form: Form,
    pub content: Content,
    pub trace: StrokeTrace,
}

impl Piece {
    fn path(form: Form, path: Path2DItem, trace: Option<StrokeTrace>) -> Self {
        let trace = trace.unwrap_or_else(|| {
            let closed = matches!(path.cmds.last(), Some(PathCmd::Close));
            let tip = if closed { Endpoint::Closed } else { Endpoint::Natural };
            StrokeTrace {
                span: StrokeSpan { arc: [0., paths::length(&path.cmds)], start: tip, end: tip, chain: 0 },
                limits: StrokeLimits::default(),
            }
        });
        Self { form, content: Content::Path(path), trace }
    }

    pub fn view(self, id: usize, site: Site<'_>, b: &mut Budget) -> Result<(PaintView, StrokeTrace)> {
        let span = self.trace.span;
        let source = &site.item.source;
        paths::charge_source(b, source)?;
        b.array::<usize>("panel path", site.panel.len())?;
        b.array::<usize>("stack path", site.stack.len())?;
        let phase = if let Content::Path(p) = &self.content {
            paths::validate_path(p)?;
            p.stroke.as_ref().map_or(0., |s| s.dash_phase(f64::from(p.dash_offset_pt)))
        } else {
            0.
        };
        let view = PaintView {
            id,
            panel: site.panel.to_vec(),
            stack: site.stack.to_vec(),
            source: source.clone(),
            form: self.form,
            stroke_id: brush_id(source, span.chain),
            phase,
            arc: span.arc,
            start: span.start,
            end: span.end,
            content: self.content,
        };
        Ok((view, self.trace))
    }
}

fn partition(bands: &[Band], budget: &mut Budget) -> Result<Vec<Piece>> {
    let mut out = budget.vector("band partitions", bands.len())?;
    let mut covered = Region2Data::empty();
    // Resolve each fitted boundary once. Even if a lossy fit crosses the
    // preceding threshold locally, the uppermost paint owns that cell.
    for b in bands.iter().rev() {
        let path = &b.path;
        budget.array::<[f64; 2]>("threshold knots", path.cmds.len())?;
        let full = region_from_path(path.fill_rule, AssetFlattenSpec::default(), &path.cmds).map_err(Error::invalid)?;
        let own = if covered.is_empty() { full.clone() } else { region_bool(RegionOp::Difference, &full, &covered) };
        covered = if covered.is_empty() { full } else { region_bool(RegionOp::Union, &full, &covered) };
        if own.is_empty() {
            continue;
        }
        budget.array::<ProfileRegion>("band components", own.components.capacity())?;
        for part in &own.components {
            budget.array::<Vec<[f64; 2]>>("holes", part.holes.capacity())?;
            for r in std::iter::once(&part.outer).chain(&part.holes) {
                budget.array::<[f64; 2]>("band vertices", r.capacity())?;
            }
        }
        let band = BandView {
            level: b.level,
            levels: b.levels,
            range: b.range,
            color: path.fill.unwrap(),
            rule: path.fill_rule,
            regions: own.components,
        };
        let trace =
            StrokeTrace { span: StrokeSpan { chain: b.level, ..Default::default() }, limits: StrokeLimits::default() };
        out.push(Piece { form: Form::Band, content: Content::Band(band), trace });
    }
    out.reverse();
    Ok(out)
}

fn curve_parts(curve: &mathdraw_core::ProjectedCurve2D, b: &mut Budget) -> Result<Vec<Piece>> {
    let mut pieces = vec![];
    for seg in curve.segments.iter().filter(|s| s.visible) {
        let mut arc = seg.span.arc[0];
        let mut add = |points: &[glam::DVec2], style: &mathdraw_core::StrokeStyle, phase: f64| {
            let mut cmds = vec![];
            paths::poly(&mut cmds, points, false);
            let len = points.windows(2).map(|w| w[0].distance(w[1])).sum::<f64>();
            let start = if points.first() == seg.points.first() { seg.span.start } else { Endpoint::Join };
            let end = if points.last() == seg.points.last() { seg.span.end } else { Endpoint::Join };
            let span = StrokeSpan { start, end, chain: seg.span.chain, arc: [arc, arc + len] };
            arc += len;
            let trace = StrokeTrace { span, limits: curve.limits.clone() };
            pieces.push(Piece::path(Form::Stroke, paths::stroke(cmds, style, phase), Some(trace)));
        };
        b.check("curve coordinates", super::budget::bytes::<PathCmd>(seg.points.len())?)?;
        if let Some(colors) = &seg.colors {
            crate::colored::spans(seg, colors, &curve.visible_stroke, &mut add);
        } else {
            add(&seg.points, &curve.visible_stroke, seg.dash_offset_pt);
        }
    }
    b.array::<Piece>("curve pieces", pieces.capacity())?;
    Ok(pieces)
}

fn outline_parts(o: &mathdraw_core::ProjectedOutline2D, b: &mut Budget) -> Result<Vec<Piece>> {
    let mut parts = b.vector("outline pieces", o.paths.spans.len())?;
    for ((run, &span), limits) in o.paths.runs().zip(&o.paths.spans).zip(&o.limits) {
        let start = run[0].p0;
        let mut cmds = vec![PathCmd::MoveTo { x: start.x, y: start.y }];
        for seg in run {
            let (x, y) = (seg.p3.x, seg.p3.y);
            cmds.push(if seg.is_line() {
                PathCmd::LineTo { x, y }
            } else {
                PathCmd::CubicTo { x1: seg.p1.x, y1: seg.p1.y, x2: seg.p2.x, y2: seg.p2.y, x, y }
            });
        }
        let trace = StrokeTrace { span, limits: limits.clone() };
        parts.push(Piece::path(Form::Stroke, paths::stroke(cmds, &o.stroke, 0.), Some(trace)));
    }
    Ok(parts)
}

pub(super) fn path_part(item: &Path2DItem, form: Form) -> Path2DItem {
    let mut path = item.clone();
    if form == Form::Stroke {
        path.fill = None;
    } else {
        path.stroke = None;
        path.dash_offset_pt = 0.;
    }
    path
}

pub(super) fn pieces(site: Site<'_>, b: &mut Budget) -> Result<Vec<Piece>> {
    let items = match &site.item.ink {
        Ink::Path(p) => {
            b.check("path coordinates", super::budget::bytes::<PathCmd>(p.cmds.len())?)?;
            site.forms()
                .iter()
                .map(|&form| Piece::path(form, path_part(p, form), site.item.trace.as_deref().cloned()))
                .collect()
        }
        Ink::Polys(polys) => polys
            .iter()
            .map(|p| {
                let mut cmds = vec![];
                if p.contours.is_empty() {
                    for tri in &p.tris {
                        paths::poly(&mut cmds, tri, true);
                    }
                } else {
                    for ring in &p.contours {
                        paths::poly(&mut cmds, ring, true);
                    }
                }
                let fill = Path2DItem {
                    cmds,
                    fill: Some(p.color),
                    stroke: None,
                    dash_offset_pt: 0.,
                    fill_rule: FillRule::EvenOdd,
                };
                Piece::path(Form::Fill, fill, None)
            })
            .collect(),
        Ink::Edges(s) => {
            let pen = s.mesh.material.mesh_edge.as_ref().unwrap().style();
            let mut parts = b.vector("grid strokes", s.edges().len())?;
            for e in s.edges() {
                let mut cmds = Vec::new();
                paths::poly(&mut cmds, &[e.a, e.b], false);
                parts.push(Piece::path(Form::Stroke, paths::stroke(cmds, pen, 0.), Some(e.trace.clone())));
            }
            parts
        }
        Ink::Curve(c) => curve_parts(c, b)?,
        Ink::Outline(o) => outline_parts(o, b)?,
        Ink::Bands(bs) => return partition(bs, b),
        _ => return Err(Error::invalid("rewrite requires a path or a scalar band")),
    };
    for piece in &items {
        if let Content::Path(path) = &piece.content {
            paths::charge_path(b, path)?;
        }
    }
    Ok(items)
}
