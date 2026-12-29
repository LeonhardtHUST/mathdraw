//! HLR clips centerlines. Limit the physical stroke at a visible-to-hidden
//! transition so its cap cannot overpaint the face or the rim of a foreground surface.
use super::*;
use crate::tolerance::parametric;
use crate::visibility::StrokeLayer;
use i_overlay::mesh::float::{outline::offset::OutlineOffset, style::OutlineStyle};

use std::sync::Arc;

#[derive(Debug)]
pub struct Boundary {
    pub source: usize,
    rims: Vec<Vec<DVec2>>,
    ink: Vec<Vec<[f64; 2]>>,
    half_width: f64,
}

// A single index is shared by curves and outlines of this projection.
// Build a footprint only when a hidden-line interruption touches its box.
pub(super) struct Rims<'a> {
    pub meshes: &'a [ProjectedMesh2D],
    pub raw: &'a [&'a SceneMesh],
    index: std::cell::OnceCell<order::BvhIndex>,
    shapes: Vec<std::cell::OnceCell<Arc<Boundary>>>,
}

impl<'a> Rims<'a> {
    pub fn new(meshes: &'a [ProjectedMesh2D], raw: &'a [&'a SceneMesh]) -> Self {
        Self { meshes, raw, index: Default::default(), shapes: vec![Default::default(); meshes.len()] }
    }

    fn index(&self) -> order::BvhIndex {
        let boxes = self
            .meshes
            .iter()
            .map(|m| {
                m.front_tris
                    .iter()
                    .chain(&m.back_tris)
                    .flat_map(|t| t.p)
                    .fold((DVec2::splat(f64::INFINITY), DVec2::splat(f64::NEG_INFINITY)), |(lo, hi), p| {
                        (lo.min(p), hi.max(p))
                    })
            })
            .collect::<Vec<_>>();
        let live = (0..boxes.len()).filter(|&i| boxes[i].0.is_finite()).collect();
        order::BvhIndex::build(live, |i| boxes[i])
    }

    fn footprint(&self, i: usize) -> &Arc<Boundary> {
        self.shapes[i].get_or_init(|| {
            let mesh = &self.meshes[i];
            let source = mesh.source_mesh;
            let half_width = self.raw[source].silhouette_stroke.as_ref().map_or(0., |s| 0.5 * f64::from(s.width_pt));
            let triangles = mesh.front_tris.iter().chain(&mesh.back_tris).map(|t| t.p).collect::<Vec<_>>();
            let rims = dissolve_tris_to_contours(&triangles);
            let paths = rims.iter().map(|r| r.iter().map(|p| p.to_array()).collect::<Vec<_>>()).collect::<Vec<_>>();
            let ink = if half_width > 0. {
                paths.outline(&OutlineStyle::new(half_width)).into_iter().flatten().collect()
            } else {
                paths
            };
            Arc::new(Boundary { source, rims, ink, half_width })
        })
    }

    pub fn edge_contacts(&self) -> Vec<(usize, bool, usize, StrokeLimits)> {
        let mut cuts = vec![];
        for (i, m) in self.meshes.iter().enumerate() {
            for (front, edges) in [(false, &m.back_mesh_edges), (true, &m.front_mesh_edges)] {
                cuts.extend(edges.iter().enumerate().filter_map(|(j, e)| {
                    let span = e.trace.span;
                    let points = [(span.start, e.a), (span.end, e.b)]
                        .into_iter()
                        .filter_map(|(end, p)| (end == Endpoint::Occluded).then_some(p));
                    let masks = self.at(points, Some(m.source_mesh), false);
                    (!masks.contacts.is_empty()).then_some((i, front, j, masks))
                }));
            }
        }
        cuts
    }

    pub fn at(&self, points: impl IntoIterator<Item = DVec2>, host: Option<usize>, glass: bool) -> StrokeLimits {
        let mut contacts = vec![];
        let mut ids = vec![];
        let pad = DVec2::splat(ScreenTolerancePt::CONTOUR_SNAP_PT);
        for p in points {
            ids.clear();
            self.index.get_or_init(|| self.index()).query(p - pad, p + pad, &mut ids);
            for &i in &ids {
                let mesh = &self.meshes[i];
                if Some(mesh.source_mesh) == host
                    || (!glass && Opacity::of(mesh.material.base_color.a) != Opacity::Opaque)
                {
                    continue;
                }
                let head = self.footprint(i);
                if head.rims.iter().any(|ring| on_rim(p, ring)) {
                    contacts.push((p, head.clone()));
                }
            }
        }
        if contacts.is_empty() {
            StrokeLimits::default()
        } else {
            StrokeLimits { contacts: Arc::new(contacts) }
        }
    }
}

fn on_rim(p: DVec2, ring: &[DVec2]) -> bool {
    let eps_sq = crate::ScreenTolerancePt::CONTOUR_SNAP_PT.powi(2);
    ring.iter()
        .zip(ring.iter().cycle().skip(1))
        .any(|(&a, &b)| crate::geometry::polyline::dist_sq_point_segment(p, a, b) <= eps_sq)
}

#[test]
fn a_collapsed_rim_segment_has_its_endpoint_distance() {
    let p = DVec2::new(42., 17.);
    assert!(on_rim(p, &[p, p]));
    assert!(!on_rim(p + DVec2::X, &[p, p]));
    assert!(on_rim(p + DVec2::X, &[p, p, p + 2. * DVec2::X]));
    assert!(!on_rim(p, &[]));
}

fn rect(lo: DVec2, hi: DVec2) -> [[f64; 2]; 4] {
    [lo.to_array(), [hi.x, lo.y], hi.to_array(), [lo.x, hi.y]]
}

fn contacts(curve: &Curve3D, segments: &[CurveSegment2D]) -> Vec<DVec2> {
    let mut points = Vec::new();
    for pair in segments.windows(2) {
        if pair[0].visible == pair[1].visible {
            continue;
        }
        if let (Some(&a), Some(&b)) = (pair[0].points.last(), pair[1].points.first()) {
            if a.distance(b) <= crate::ScreenTolerancePt::CONTOUR_SNAP_PT {
                points.push(a);
            }
        }
    }
    // In a side view a shaft can touch the rim without any hidden interval.
    for marker in &curve.markers {
        if !matches!(marker.kind, MarkerKind::Cone3D { .. }) {
            continue;
        }
        if marker.position <= parametric::MARKER_ENDPOINT_EPS {
            points.extend(segments.first().filter(|s| s.visible).and_then(|s| s.points.first()).copied());
        } else if marker.position >= 1.0 - parametric::MARKER_ENDPOINT_EPS {
            points.extend(segments.last().filter(|s| s.visible).and_then(|s| s.points.last()).copied());
        }
    }
    points
}

impl Default for StrokeLimits {
    fn default() -> Self {
        static EMPTY: std::sync::OnceLock<StrokeLimits> = std::sync::OnceLock::new();
        EMPTY.get_or_init(|| Self { contacts: Arc::new(Vec::new()) }).clone()
    }
}

#[derive(Clone, Debug)]
pub struct StrokeLimits {
    // A curve retains only the rims incident on an interruption in its ink.
    pub contacts: Arc<Vec<(DVec2, Arc<Boundary>)>>,
}

impl Boundary {
    pub fn heap_bytes(&self) -> usize {
        self.rims.capacity() * size_of::<Vec<DVec2>>()
            + self.rims.iter().map(|r| r.capacity() * size_of::<DVec2>()).sum::<usize>()
            + self.ink.capacity() * size_of::<Vec<[f64; 2]>>()
            + self.ink.iter().map(|r| r.capacity() * size_of::<[f64; 2]>()).sum::<usize>()
    }
}

impl StrokeLimits {
    /// Intersect only the neighbourhood of each protected endpoint with
    /// its incident rim or the end section of a truncated centreline.
    pub fn clip(&self, reach_pt: f64, vp: (f64, f64), sections: &[(DVec2, DVec2)]) -> Option<Vec<ClipContour2D>> {
        let mut masks = Vec::new();
        for (p, head) in self.contacts.iter() {
            let reach = DVec2::splat(reach_pt + head.half_width);
            masks.extend(
                rect(*p - reach, *p + reach)
                    .overlay(&head.ink, OverlayRule::Intersect, FillRule::NonZero)
                    .into_iter()
                    .flatten(),
            );
        }
        for &(p, dir) in sections {
            if self.contacts.iter().any(|(q, _)| p.distance(*q) <= crate::ScreenTolerancePt::CONTOUR_SNAP_PT) {
                continue;
            }
            let out = dir * reach_pt;
            let side = out.perp();
            masks.push([p - side, p - side + out, p + side + out, p + side].map(|v| v.to_array()).to_vec());
        }
        if masks.is_empty() {
            return None;
        }
        Some(
            rect(DVec2::ZERO, DVec2::new(vp.0, vp.1))
                .overlay(&masks, OverlayRule::Difference, FillRule::NonZero)
                .into_iter()
                .flatten()
                .map(|ring| ClipContour2D { points: ring.into_iter().map(DVec2::from_array).collect() })
                .collect(),
        )
    }
}

impl Projection {
    pub(crate) fn curve(&mut self, before: usize, source: Source, mut curve: ProjectedCurve2D) {
        let alpha = curve.visible_stroke.color.a;
        let grouped = alpha < 1. && curve.segments.iter().any(|s| s.visible && s.colors.is_some());
        if grouped {
            curve.visible_stroke.color.a = 1.;
        }
        let item = Paint::new(source, Ink::Curve(curve.into()));
        let item = if grouped { Paint::group(alpha, PaintGroup::new(vec![item])) } else { item };
        self.placed.push((before, item));
    }
}

pub(super) fn render(
    panel: &mut Projection,
    curves: &[Curve3D],
    rims: &Rims<'_>,
    ctx: &crate::VisibilityContext,
    cover: &order::Cover,
    policy: LineVisibility,
) -> Result<(), crate::surface::TransformError> {
    let mut remaining = crate::ScreenTolerancePt::MAX_COLOR_DASH_INTERVALS;
    let mut foreground = Vec::new();
    for (index, curve) in curves.iter().enumerate() {
        let slots = route(curve, ctx, cover, policy);
        for (layer, segments) in slots {
            let before = layer.before();
            let pen = Pen::stroke(layer.hidden(), curve.hidden_stroke.as_ref());
            let source = Source::new(SourceNode::Curve(index), PaintRole::Curve).with_pen(pen);
            let visible_stroke = if layer.hidden() {
                let Some(style) = curve.hidden_stroke.as_ref() else {
                    continue;
                };
                style.style().clone()
            } else {
                curve.visible_stroke.clone()
            };
            for seg in segments.iter().filter(|s| s.needs_dash_expansion(&visible_stroke)) {
                remaining = remaining
                    .checked_sub(seg.dash_interval_bound(&visible_stroke))
                    .ok_or(crate::surface::TransformError::ColorDashOverflow)?;
            }
            let points = contacts(curve, &segments);
            let limits = rims.at(points, None, false);
            let visible_clip =
                limits.clip(f64::from(visible_stroke.width_pt), panel.viewport_pt, &[]).unwrap_or_default();
            let projected = ProjectedCurve2D { segments, visible_clip, visible_stroke, limits };
            if before == cover.end && !layer.hidden() {
                foreground.push((source, projected));
            } else {
                panel.curve(before, source, projected);
            }
        }
    }
    for (source, projected) in foreground {
        panel.curve(cover.end, source, projected);
    }
    Ok(())
}

type Runs = std::collections::BTreeMap<StrokeLayer, Vec<CurveSegment2D>>;

#[derive(Default)]
struct StrokeRun {
    layer: Option<StrokeLayer>,
    length: f64,
    arc: f64,
    tail: DVec2,
}

impl StrokeRun {
    // Preserve the phase across changes of paint layer, including a return
    // to an earlier layer. Never bridge a short gap left in another layer.
    fn push(&mut self, runs: &mut Runs, layer: StrokeLayer, piece: crate::hlr::HlrColorPiece, ends: [Endpoint; 2]) {
        let (a, b, visible, color) = piece;
        let contiguous = self.tail.distance(a) < crate::ScreenTolerancePt::CONTOUR_SNAP_PT;
        if !contiguous || self.layer.is_none_or(|last| last.hidden() != layer.hidden()) {
            self.length = 0.;
        }
        let next_arc = self.arc + a.distance(b);
        let append = self.layer == Some(layer)
            && crate::hlr::try_append_piece(runs.get_mut(&layer).unwrap(), a, b, visible, color);
        if !append {
            let mut start = ends[0];
            if let Some(prev) =
                self.layer.and_then(|k| runs.get_mut(&k)).and_then(|v| v.last_mut()).filter(|_| contiguous)
            {
                start = if prev.visible && visible { Endpoint::Join } else { Endpoint::Occluded };
                prev.span.end = start;
            }
            runs.entry(layer).or_default().push(CurveSegment2D {
                span: StrokeSpan { start, end: ends[1], arc: [self.arc, next_arc], chain: 0 },
                points: vec![a, b],
                colors: color.map(|(ca, cb)| vec![ca, cb]),
                visible,
                dash_offset_pt: self.length,
            });
        } else {
            let span = &mut runs.get_mut(&layer).unwrap().last_mut().unwrap().span;
            span.arc[1] = next_arc;
            span.end = ends[1];
        }
        self.arc = next_arc;
        self.length += a.distance(b);
        self.layer = Some(layer);
        self.tail = b;
    }
}

// Return the paint slot just below the first transmitting surface.
// An opaque blocker stops all in-scene ink.
pub(super) fn through_glass(
    mid: DVec3,
    ctx: &crate::VisibilityContext,
    cover: &order::Cover,
    visible_support: Option<usize>,
) -> Option<usize> {
    let (p, z) = ctx.camera.project_point(mid, ctx.viewport_pt)?;
    let (before, transmission) = cover.at(p, z, visible_support);
    (before < cover.end && transmission > 0.).then_some(before)
}

pub(super) fn hidden_layer(
    pen: &HiddenStroke,
    cover: &order::Cover,
    in_scene: impl FnOnce() -> Option<usize>,
) -> Option<StrokeLayer> {
    match pen {
        HiddenStroke::InScene(_) => in_scene(),
        HiddenStroke::AboveFills(_) => Some(cover.end),
    }
    .map(StrokeLayer::Hidden)
}

fn curve_layer(
    curve: &Curve3D,
    visible: bool,
    mid: DVec3,
    ctx: &crate::VisibilityContext,
    cover: &order::Cover,
    policy: LineVisibility,
) -> Option<StrokeLayer> {
    if cover.behind_marker(mid, ctx) {
        return None;
    }
    if visible {
        return Some(StrokeLayer::Visible(cover.end));
    }
    let slot = through_glass(ctx.ray_origin(mid), ctx, cover, None);
    if policy == LineVisibility::OpaqueOnly && slot.is_some() {
        return slot.map(StrokeLayer::Visible);
    }
    hidden_layer(curve.hidden_stroke.as_ref()?, cover, || slot)
}

fn route(curve: &Curve3D, ctx: &crate::VisibilityContext, cover: &order::Cover, policy: LineVisibility) -> Runs {
    use crate::hlr::{lerp_rgba, split_curve_segment};
    let (points, cols) = crate::markers::trim_shaft(curve, ctx);
    let tip = |t: f64| {
        if curve.markers.iter().any(|m| {
            (m.position - t).abs() <= parametric::MARKER_ENDPOINT_EPS
                && matches!(m.kind, MarkerKind::Cone3D { .. } | MarkerKind::ScreenAsset { tip: true, .. })
        }) {
            Endpoint::Arrow
        } else if points.first() == points.last() {
            Endpoint::Closed
        } else {
            Endpoint::Natural
        }
    };
    let ends = [tip(0.), tip(1.)];
    let mut pieces = Vec::new();
    let mut slots = Runs::new();
    let mut run = StrokeRun::default();
    for (i, pair) in points.windows(2).enumerate() {
        pieces.clear();
        split_curve_segment(pair[0], pair[1], ctx, &mut pieces);
        for &(a, b, vis, lo, hi) in &pieces {
            let color = cols.as_ref().filter(|cs| cs.len() == points.len()).map(|cs| {
                let c = |t| lerp_rgba(cs[i], cs[i + 1], t);
                (c(lo), c(hi))
            });
            let mid = pair[0].lerp(pair[1], (lo + hi) * 0.5);
            let target = curve_layer(curve, vis, mid, ctx, cover, policy);
            let layer = target.unwrap_or(StrokeLayer::Visible(cover.end));
            let start = if i == 0 && lo == 0. { ends[0] } else { Endpoint::Clipped };
            let end = if i + 2 == points.len() && hi == 1. { ends[1] } else { Endpoint::Clipped };
            run.push(&mut slots, layer, (a, b, target.is_some(), color), [start, end]);
        }
    }
    slots
}
