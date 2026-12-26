//! Precise outlines and local colour support for clipped Gouraud meshes.
use crate::scene::{ccw_tri_2d, order, ProjectedTri2D};
use crate::tolerance::ScreenTolerancePt;
use crate::types::ColorRgba;
use crate::RenderError;
use glam::DVec2;
use i_overlay::core::fill_rule::FillRule;
use i_overlay::core::overlay_rule::OverlayRule;
use i_overlay::float::overlay::{FloatOverlay, OverlayOptions};

#[path = "shading_regions.rs"]
mod shading_regions;

/// One polygon loop in an even-odd clip path.
#[derive(Clone, Debug)]
pub struct ClipContour2D {
    pub points: Vec<DVec2>,
}

/// Ordered affine colour fields and their boundary colours. Off-clip
/// support is generated only while writing a PDF, never in a scene.
pub struct GouraudMesh {
    pub clip: Vec<ClipContour2D>,
    pub tris: Vec<ProjectedTri2D>,
    pub rim: Vec<Rim>,
}

/// One opacity application. The entire visible domain is clipped once.
pub struct GouraudLayer {
    pub clip: Vec<ClipContour2D>,
    pub regions: Vec<GouraudMesh>,
}

pub(crate) fn outline(tris: &[ProjectedTri2D]) -> Vec<ClipContour2D> {
    let triangles: Vec<_> = tris.iter().filter_map(|t| ccw_tri_2d(t.p[0], t.p[1], t.p[2])).collect();
    if triangles.is_empty() {
        return Vec::new();
    }
    // Even a straight outline can have several different colour gradients.
    let mut opts = OverlayOptions::default();
    opts.preserve_output_collinear = true;
    let paths: Vec<_> = triangles.iter().map(|t| t.as_slice()).collect();
    FloatOverlay::with_subj_custom(&paths, opts, Default::default())
        .overlay(OverlayRule::Union, FillRule::NonZero)
        .into_iter()
        .flatten()
        .map(|ring| ClipContour2D { points: ring.into_iter().map(DVec2::from_array).collect() })
        .collect()
}

fn mix(a: ColorRgba, b: ColorRgba, t: f32) -> ColorRgba {
    ColorRgba::new(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)
}

// Match the entire segment, not two independent vertices. At a junction
// several unrelated surfaces may meet at exactly the same point.
fn edge_colors(tris: &[ProjectedTri2D], ids: &[usize], a: DVec2, b: DVec2) -> Result<[ColorRgba; 2], RenderError> {
    let mut best = f64::INFINITY;
    let mut colors = None;
    for &idx in ids.iter().rev() {
        let tri = &tris[idx];
        for k in 0..3 {
            let j = (k + 1) % 3;
            let p = tri.p[k];
            let v = tri.p[j] - p;
            let scale = v.length_squared().max(ScreenTolerancePt::SEG_LEN_SQ_MIN_PT2);
            let t = [a, b].map(|q| ((q - p).dot(v) / scale).clamp(0., 1.));
            let err = a.distance_squared(p + v * t[0]).max(b.distance_squared(p + v * t[1]));
            if err >= best {
                continue;
            }
            best = err;
            let pair = t.map(|u| mix(tri.vertex_colors[k], tri.vertex_colors[j], u as f32));
            colors = Some(pair);
            if err < ScreenTolerancePt::CONTOUR_SNAP_PT.powi(2) {
                return Ok(pair);
            }
        }
    }
    colors.ok_or(RenderError::InvalidVisibilityRegion)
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

    fn faces(self, other: Self) -> bool {
        self.normal.dot(other.a - self.a).max(self.normal.dot(other.b - self.a)) > ScreenTolerancePt::CONTOUR_SNAP_PT
    }

    fn distance(self, p: DVec2) -> f64 {
        let ab = self.b - self.a;
        let t = ((p - self.a).dot(ab) / ab.length_squared()).clamp(0., 1.);
        p.distance(self.a + t * ab)
    }

    fn support(self, edges: &[Self], ids: &[usize], colors: [ColorRgba; 2]) -> Rim {
        let d = self.normal.perp();
        let mut directions = [self.normal - d, self.normal + d];
        let mut angle = [1., 1.];
        let mut width = ScreenTolerancePt::GOURAUD_BLEED_PT;
        let mid = self.a.midpoint(self.b);
        for &i in ids {
            let other = edges[i];
            if !self.faces(other) || !other.faces(self) {
                continue;
            }
            // At a contact, the two incident edges divide their exterior
            // wedge along its bisector, independent of loop traversal.
            let contact = if self.a == other.b {
                Some(0)
            } else if self.b == other.a {
                Some(1)
            } else {
                None
            };
            if let Some(k) = contact {
                let cos = self.normal.dot(other.normal);
                if cos < angle[k] {
                    angle[k] = cos;
                    directions[k] = self.normal + other.normal;
                }
                continue;
            }
            // Choose the largest dyadic displacement short of the facing rim.
            // Width is a geometric attribute of this edge, never a layer count.
            let clearance = other.distance(mid);
            while width >= clearance && width > ScreenTolerancePt::GOURAUD_MIN_BLEED_PT {
                width *= 0.5;
            }
        }
        let directions = directions.map(|v| (v / v.abs().max_element()).round());
        Rim { ends: [self.a, self.b], directions, width, colors }
    }
}

pub struct Rim {
    ends: [DVec2; 2],
    directions: [DVec2; 2],
    pub width: f64,
    colors: [ColorRgba; 2],
}

fn rims(tris: &[ProjectedTri2D], clip: &[ClipContour2D]) -> Result<Vec<Rim>, RenderError> {
    let index = order::Index::projected(tris);
    let mut edges = Vec::new();
    let mut loops = Vec::with_capacity(clip.len());
    for c in clip {
        let start = edges.len();
        for (&a, &b) in c.points.iter().zip(c.points.iter().cycle().skip(1)) {
            if a != b {
                edges.push(Segment::new(a, b));
            }
        }
        loops.push(start..edges.len());
    }
    let nearby = order::BvhIndex::build((0..edges.len()).collect(), |i| {
        let Segment { a, b, .. } = edges[i];
        (a.min(b), a.max(b))
    });
    let pad = DVec2::splat(ScreenTolerancePt::GOURAUD_BLEED_PT);
    let mut ids = Vec::new();
    let mut rim: Vec<Rim> = Vec::with_capacity(edges.len());
    for range in loops {
        let mut deviation = 0.;
        let start = rim.len();
        for &edge in &edges[range] {
            let (lo, hi) = (edge.a.min(edge.b), edge.a.max(edge.b));
            index.touching(lo, hi, &mut ids);
            let colors = edge_colors(tris, &ids, edge.a, edge.b)?;
            nearby.query(lo - pad, hi + pad, &mut ids);
            let next = edge.support(&edges, &ids, colors);
            if !rim[start..].last_mut().is_some_and(|r| r.extend(&next, &mut deviation)) {
                rim.push(next);
                deviation = 0.;
            }
        }
    }
    Ok(rim)
}

impl Rim {
    // Only the off-clip support can follow a chord. Keep the exact colour
    // field and every clip vertex, including the knots of a straight edge.
    fn extend(&mut self, next: &Self, deviation: &mut f64) -> bool {
        let rgba = |c: ColorRgba| [c.r, c.g, c.b, c.a];
        let constant = [rgba(self.colors[0]); 2];
        if self.colors.map(rgba) != constant || next.colors.map(rgba) != constant {
            return false;
        }
        let [a, b] = self.ends;
        let [start, c] = next.ends;
        let d = c - a;
        if b != start || d.dot(b - a) <= 0. || d.dot(c - b) <= 0. {
            return false;
        }
        let directions = [self.directions[0], next.directions[1]];
        let normal = Segment::new(a, c).normal;
        if d.dot(directions[0]) > 0.
            || d.dot(directions[1]) < 0.
            || directions.iter().any(|&v| normal.dot(v) < ScreenTolerancePt::RIM_MIN_PROJECTION)
        {
            return false;
        }
        // The previous chord lies between its endpoints' signed distances
        // from the new chord. Adding the sag bounds every omitted vertex.
        let sag = normal.dot(b - a);
        let width = self.width.min(next.width);
        if sag < 0. || sag + *deviation > width * ScreenTolerancePt::RIM_CHORD_ERROR {
            return false;
        }
        *deviation += sag;
        self.ends[1] = c;
        self.directions = directions;
        self.width = width;
        true
    }

    /// A single outward trapezoid. Both copies of an endpoint carry
    /// exactly the same RGB, including at a multi-surface junction.
    pub fn strip(&self, width: DVec2) -> [ProjectedTri2D; 2] {
        let [a, b] = self.ends;
        let u = a + self.directions[0] * width;
        let v = b + self.directions[1] * width;
        let [ca, cb] = self.colors;
        [ProjectedTri2D::from_display([a, u, b], [ca, ca, cb]), ProjectedTri2D::from_display([u, b, v], [ca, cb, cb])]
    }
}

impl GouraudMesh {
    pub fn new(tris: Vec<ProjectedTri2D>) -> Result<Self, RenderError> {
        let clip = outline(&tris);
        let rim = rims(&tris, &clip)?;
        Ok(Self { tris, clip, rim })
    }
}

// Opaque coverage can split one affine colour field into disconnected
// islands. All the pieces of a source are consecutive in its coverage layer.
// With per-facet alpha, crossing into another rank cuts the field itself.
fn colour_fields<'a>(
    coverage: &'a [ProjectedTri2D],
    owners: &mut [usize],
    outer: Option<&'a [ProjectedTri2D]>,
) -> Vec<&'a ProjectedTri2D> {
    let mut fields = Vec::new();
    let mut previous = None;
    for (i, owner) in owners.iter_mut().enumerate() {
        let id = if outer.is_some() { *owner } else { i };
        if previous != Some(id) {
            fields.push(&outer.unwrap_or(coverage)[id]);
            previous = Some(id);
        }
        *owner = fields.len() - 1;
    }
    fields
}

fn prepare(mut layer: order::CoverageLayer, outer: Option<&[ProjectedTri2D]>) -> Result<GouraudLayer, RenderError> {
    let clip = outline(outer.unwrap_or(&layer.tris));
    let fields = colour_fields(&layer.tris, &mut layer.sources, outer);
    let slots = shading_regions::partition(&layer.tris, &layer.sources, &fields);
    let count = slots.iter().max().copied().unwrap_or(0) + 1;
    let mut ink = vec![Vec::new(); count];
    for (field, &slot) in fields.into_iter().zip(&slots).rev() {
        ink[slot].push(field.clone());
    }
    // The first region is painted under the shared clip. Only subsequent
    // regions need a separate path for their visible fragments.
    let mut masks = vec![Vec::new(); count];
    for (tri, owner) in layer.tris.into_iter().zip(layer.sources) {
        let slot = slots[owner];
        if slot != 0 {
            masks[slot].push(tri);
        }
    }
    let mut regions = Vec::with_capacity(count);
    for (tris, mask) in ink.into_iter().zip(masks) {
        let boundary = if count == 1 { clip.clone() } else { outline(&tris) };
        let rim = rims(&tris, &boundary)?;
        let clip = if mask.is_empty() { boundary } else { outline(&mask) };
        regions.push(GouraudMesh { tris, clip, rim });
    }
    Ok(GouraudLayer { clip, regions })
}

/// Resolve opacity before partitioning along discontinuities in the RGB field.
pub fn gouraud_layers(tris: &[ProjectedTri2D], per_facet: bool) -> Result<Vec<GouraudLayer>, RenderError> {
    order::coverage_layers(tris, !per_facet)?
        .into_iter()
        .map(|visible| prepare(visible, (!per_facet).then_some(tris)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn polygon_clip_preserves_exact_vertices_and_adds_bleed_skirt() {
        let n = 12;
        let r = 20.0_f64;
        let c = ColorRgba::new(0.8, 0.3, 0.2, 1.0);
        let mut tris = Vec::new();
        for i in 0..n {
            let a0 = 2.0 * std::f64::consts::PI * (i as f64) / (n as f64);
            let a1 = 2.0 * std::f64::consts::PI * ((i + 1) as f64) / (n as f64);
            tris.push(ProjectedTri2D {
                source_face: u32::MAX,
                p: [DVec2::ZERO, DVec2::new(r * a0.cos(), r * a0.sin()), DVec2::new(r * a1.cos(), r * a1.sin())],
                depth: 1.0,
                depth_key: glam::DVec3::splat(-1.),
                color: c,
                vertex_colors: [c, c, c],
                front_facing: true,
            });
        }
        let orig_len = tris.len();
        let mesh = GouraudMesh::new(tris).unwrap();
        let contours = mesh.clip;
        assert_eq!(contours.len(), 1);
        assert_eq!(contours[0].points.len(), n);
        assert_eq!(mesh.tris.len(), orig_len);
        assert_eq!(mesh.rim.len(), n);
        for p in &contours[0].points {
            assert!((p.length() - r).abs() < 1e-6);
        }
    }

    #[test]
    fn hexagon_cube_silhouette_stays_strictly_polygonal() {
        let c = ColorRgba::new(0.2, 0.4, 0.8, 1.0);
        let tris = vec![
            ProjectedTri2D {
                source_face: u32::MAX,
                p: [DVec2::new(0.0, 0.0), DVec2::new(10.0, 0.0), DVec2::new(10.0, 10.0)],
                depth: 1.0,
                depth_key: glam::DVec3::splat(-1.),
                color: c,
                vertex_colors: [c, c, c],
                front_facing: true,
            },
            ProjectedTri2D {
                source_face: u32::MAX,
                p: [DVec2::new(0.0, 0.0), DVec2::new(10.0, 10.0), DVec2::new(0.0, 10.0)],
                depth: 1.0,
                depth_key: glam::DVec3::splat(-1.),
                color: c,
                vertex_colors: [c, c, c],
                front_facing: true,
            },
        ];
        let mesh = GouraudMesh::new(tris).unwrap();
        let contours = mesh.clip;
        assert_eq!(contours.len(), 1);
        assert_eq!(contours[0].points.len(), 4);
    }

    #[test]
    fn bleed_skirt_samples_frontmost_triangle_at_shared_rim_vertex() {
        let dark = ColorRgba::new(0.05, 0.05, 0.05, 1.0);
        let bright = ColorRgba::new(0.95, 0.80, 0.15, 1.0);
        // Painter's order: dark back cap (index 0) behind bright lit cone wall (index 1),
        // sharing the rim edge (0,0)-(10,0).
        let tris = vec![
            ProjectedTri2D {
                source_face: 0,
                p: [DVec2::new(0.0, 0.0), DVec2::new(10.0, 0.0), DVec2::new(5.0, 5.0)],
                depth: 2.0,
                depth_key: glam::DVec3::splat(-2.0),
                color: dark,
                vertex_colors: [dark, dark, dark],
                front_facing: false,
            },
            ProjectedTri2D {
                source_face: 1,
                p: [DVec2::new(0.0, 0.0), DVec2::new(10.0, 0.0), DVec2::new(5.0, 8.0)],
                depth: 1.0,
                depth_key: glam::DVec3::splat(-1.0),
                color: bright,
                vertex_colors: [bright, bright, bright],
                front_facing: true,
            },
        ];
        let sampled = edge_colors(&tris, &[0, 1], DVec2::ZERO, DVec2::new(10., 0.)).unwrap()[0];
        assert!(
            sampled.r > 0.8 && sampled.g > 0.7,
            "bleed skirt must sample frontmost lit triangle color, got {sampled:?}"
        );
    }
}
