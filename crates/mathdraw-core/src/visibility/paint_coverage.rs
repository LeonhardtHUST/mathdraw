//! One-sided colour support for a partition of a visible surface.
//!
//! At a shared boundary the earlier paint must cover both sides, and the
//! later paint must stop at its exact edge. Clipping both paints there
//! independently leaves a fraction of an unrelated third colour underneath.
use super::{ccw_tri_2d, order, union, ClipContour2D, Junctions, Paint, ProjectedTri2D};
use crate::geometry::polyline::simplify_ring;
use crate::tolerance::{angular, ScreenTolerancePt};
use glam::DVec2;
use i_overlay::core::{fill_rule::FillRule, overlay_rule::OverlayRule};
use i_overlay::float::overlay::FloatOverlay;

type Path = Vec<[f64; 2]>;
const WIDTH: f64 = ScreenTolerancePt::PAINT_OVERLAP_PT;
const CHORD: f64 = ScreenTolerancePt::PAINT_CHORD_PT;

/// Index the disjoint visible fragments, not the source faces which
/// can extend under completely unrelated objects.
pub(super) struct Footprints<'a> {
    index: order::Index,
    visible: &'a [ProjectedTri2D],
    paints: &'a [Paint],
}

impl<'a> Footprints<'a> {
    pub(super) fn new(visible: &'a [ProjectedTri2D], paints: &'a [Paint]) -> Self {
        Self { index: order::Index::projected(visible), visible, paints }
    }

    fn earlier(&self, paint: Paint, mask: &[usize]) -> Vec<ClipContour2D> {
        let mut earlier = Vec::new();
        let mut hits = Vec::new();
        let pad = DVec2::splat(WIDTH + CHORD);
        for &i in mask {
            let (lo, hi) = crate::scene::tri_bbox_2d(&self.visible[i].p);
            self.index.touching(lo - pad, hi + pad, &mut hits);
            earlier.extend(hits.iter().copied().filter(|&j| self.paints[j] < paint));
        }
        earlier.sort_unstable();
        earlier.dedup();
        union(earlier.iter().map(|&i| &self.visible[i]))
    }

    // The distance selects a support width only. The boolean difference
    // below protects the complete earlier shape, including concave turns.
    fn clearance(&self, paint: Paint, at: DVec2, hits: &mut Vec<usize>) -> f64 {
        let mut gap = WIDTH;
        let pad = DVec2::splat(WIDTH);
        self.index.touching(at - pad, at + pad, hits);
        for &i in hits.iter().filter(|&&i| self.paints[i] < paint) {
            let p = self.visible[i].p;
            for k in 0..3 {
                gap = gap.min(Segment::new(p[k], p[(k + 1) % 3]).distance(at));
            }
            if gap <= ScreenTolerancePt::CONTOUR_SNAP_PT {
                return 0.;
            }
        }
        gap
    }

    pub(super) fn clip(&self, paint: Paint, mask: &[usize]) -> Vec<ClipContour2D> {
        if mask.is_empty() {
            return Vec::new();
        }
        let rings = union(mask.iter().map(|&i| &self.visible[i]));
        let protected = self.earlier(paint, mask);
        let mut knots = Junctions::new(protected.iter().flat_map(|ring| ring.points.iter().copied()).collect());
        let mut hits = Vec::new();
        let mut footprint = paths(&rings);
        let mut expanded = footprint.clone();
        for ring in &rings {
            let edges = split_edges(ring, &mut knots);
            let widths: Vec<_> = edges.iter().map(|e| self.clearance(paint, e.a.midpoint(e.b), &mut hits)).collect();
            extend(&edges, &widths, &mut expanded);
        }

        // Only the surplus may use the looser chord bound. Reunite it
        // with the original footprint before excluding earlier colours.
        let support = FloatOverlay::with_subj(&expanded).overlay(OverlayRule::Union, FillRule::NonZero);
        for path in support.into_iter().flatten() {
            let ring = simplify_ring(path.into_iter().map(DVec2::from_array).collect(), CHORD);
            if ring.len() >= 3 {
                footprint.push(ring.into_iter().map(|p| p.to_array()).collect());
            }
        }
        FloatOverlay::with_subj_and_clip(&footprint, &paths(&protected))
            .overlay(OverlayRule::Difference, FillRule::NonZero)
            .into_iter()
            .flatten()
            .map(|path| ClipContour2D { points: path.into_iter().map(DVec2::from_array).collect() })
            .collect()
    }
}

fn paths(rings: &[ClipContour2D]) -> Vec<Path> {
    rings.iter().map(|c| c.points.iter().map(|v| v.to_array()).collect()).collect()
}

// A long edge can meet several earlier and later neighbours. The ends
// of earlier intervals are the only places where ownership can change.
fn split_edges(c: &ClipContour2D, knots: &mut Junctions) -> Vec<Segment> {
    let mut path = Vec::new();
    for (&a, &b) in c.points.iter().zip(c.points.iter().cycle().skip(1)) {
        knots.edge(a, b, None, &mut path);
    }
    path.iter()
        .zip(path.iter().cycle().skip(1))
        .filter(|(a, b)| a != b)
        .map(|(&a, &b)| Segment::new(DVec2::from_array(a), DVec2::from_array(b)))
        .collect()
}

fn extend(edges: &[Segment], widths: &[f64], out: &mut Vec<Path>) {
    let n = edges.len();
    for (i, &edge) in edges.iter().enumerate().filter(|(i, _)| widths[*i] > 0.) {
        let offset = |j: usize| join(edge.normal, edges[j].normal, widths[i], widths[j]);
        let u = edge.a + offset((i + n - 1) % n);
        let v = edge.b + offset((i + 1) % n);
        for [a, b, c] in [[edge.a, u, v], [edge.a, v, edge.b]] {
            if let Some(tri) = ccw_tri_2d(a, b, c) {
                out.push(tri.to_vec());
            }
        }
    }
}

// Two free sides share their bisector. At a fixed side extend along
// its tangent, keeping the displaced corner on the same supporting line.
fn join(normal: DVec2, other: DVec2, width: f64, adjacent: f64) -> DVec2 {
    if adjacent > 0. {
        return (normal + other).normalize_or_zero() * width.min(adjacent);
    }
    let tangent = other.perp();
    let projection = tangent.dot(normal);
    if projection.abs() <= angular::PARALLEL_DOT_EPS {
        return normal * width;
    }
    tangent * (width * projection.signum())
}

/// One directed boundary segment with real ink on its left.
#[derive(Clone, Copy)]
struct Segment {
    a: DVec2,
    b: DVec2,
    normal: DVec2,
}

impl Segment {
    fn new(a: DVec2, b: DVec2) -> Self {
        Self { a, b, normal: (a - b).perp().normalize_or_zero() }
    }

    fn distance(self, p: DVec2) -> f64 {
        let ab = self.b - self.a;
        let t = ((p - self.a).dot(ab) / ab.length_squared()).clamp(0., 1.);
        p.distance(self.a + t * ab)
    }
}
