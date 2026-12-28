//! Exact outlines and paint masks for clipped Gouraud meshes.
use crate::scene::{ccw_tri_2d, order, ProjectedTri2D};
use crate::tolerance::ScreenTolerancePt;
use crate::types::ColorRgba;
use crate::RenderError;
use glam::DVec2;
use i_overlay::core::fill_rule::FillRule;
use i_overlay::core::overlay::ShapeType;
use i_overlay::core::overlay_rule::OverlayRule;
use i_overlay::float::overlay::{FloatOverlay, OverlayOptions};
use i_overlay::i_float::adapter::FloatPointAdapter;
use std::collections::BTreeMap;

#[path = "paint_coverage.rs"]
mod paint_coverage;
use paint_coverage::Footprints;

#[path = "shading_domain.rs"]
mod shading_domain;
use shading_domain::Domain;

#[path = "shading_regions.rs"]
mod shading_regions;
use shading_regions::Paint;

/// One polygon loop in an even-odd clip path.
#[derive(Clone, Debug)]
pub struct ClipContour2D {
    pub points: Vec<DVec2>,
}

/// One complete colour field. Its extension is only used for sampling,
/// never for visibility or for determining which pixels are covered.
pub struct GouraudMesh {
    pub clip: Vec<ClipContour2D>,
    pub tris: Vec<ProjectedTri2D>,
    pub support: Vec<ProjectedTri2D>,
}

/// A constant field needs only a path. Each nonuniform field is sampled once.
pub enum GouraudPaint {
    Solid([u8; 3]),
    Mesh(GouraudMesh),
}

pub struct GouraudRegion {
    /// Visible area plus support on the unpainted side of a shared edge.
    /// The first gradient uses the entire layer clip.
    pub clip: Vec<ClipContour2D>,
    pub paint: GouraudPaint,
}

/// One opacity application. The entire visible domain is clipped once.
pub struct GouraudLayer {
    pub clip: Vec<ClipContour2D>,
    pub regions: Vec<GouraudRegion>,
}

// Split a long edge at the endpoints of its shorter neighbours before
// integer conversion. Rounding AC and AB + BC separately can turn a shared
// edge into a very long, thin hole even when B is exactly on AC.
struct Junctions {
    points: Vec<DVec2>,
    tree: order::BvhIndex,
    hits: Vec<usize>,
}

impl Junctions {
    fn new(mut points: Vec<DVec2>) -> Self {
        points.sort_unstable_by(|a, b| a.x.total_cmp(&b.x).then(a.y.total_cmp(&b.y)));
        points.dedup();
        let tree = order::BvhIndex::build((0..points.len()).collect(), |i| (points[i], points[i]));
        Self { points, tree, hits: Vec::new() }
    }

    fn edge(&mut self, a: DVec2, b: DVec2, opposite: Option<DVec2>, path: &mut Vec<[f64; 2]>) {
        path.push(a.to_array());
        let delta = b - a;
        let length = delta.length();
        let dir = delta / length;
        let eps = (length * crate::tolerance::parametric::BARY_EPS).min(ScreenTolerancePt::CONTOUR_SNAP_PT);
        let pad = DVec2::splat(eps);
        self.tree.query(a.min(b) - pad, a.max(b) + pad, &mut self.hits);
        let points = &self.points;
        let along = |i: usize| dir.dot(points[i] - a);
        self.hits.retain(|&i| {
            let t = along(i);
            t > eps && t < length - eps && Some(points[i]) != opposite && dir.perp_dot(points[i] - a).abs() <= eps
        });
        self.hits.sort_unstable_by(|&i, &j| along(i).total_cmp(&along(j)));
        path.extend(self.hits.iter().map(|&i| points[i].to_array()));
    }

    // Intersections created by the union stay on its integer grid. At an
    // input vertex, use the source coordinate for both the boundary and the face
    // so a second, independent PDF quantization cannot separate them.
    fn original(&mut self, p: [f64; 2], adapter: &FloatPointAdapter<[f64; 2], i32>) -> DVec2 {
        let key = adapter.float_to_int(&p);
        let q = DVec2::from_array(p);
        let step = DVec2::splat(adapter.inv_scale());
        self.tree.query(q - step, q + step, &mut self.hits);
        self.hits
            .iter()
            .map(|&i| self.points[i])
            .filter(|v| adapter.float_to_int(&v.to_array()) == key)
            .min_by(|a, b| a.distance_squared(q).total_cmp(&b.distance_squared(q)))
            .unwrap_or(q)
    }
}

/// Exact union of projected facets, including holes and collinear knots.
pub fn outline(tris: &[ProjectedTri2D]) -> Vec<ClipContour2D> {
    union(tris.iter())
}

fn union<'a>(tris: impl Iterator<Item = &'a ProjectedTri2D>) -> Vec<ClipContour2D> {
    let triangles: Vec<_> = tris.filter_map(|t| ccw_tri_2d(t.p[0], t.p[1], t.p[2])).collect();
    if triangles.is_empty() {
        return Vec::new();
    }
    // Every knot comes from these triangles and is inside the adapter's bounds.
    let adapter = FloatPointAdapter::<[f64; 2], i32>::with_iter_conservative(triangles.iter().flatten());
    let mut opts = OverlayOptions::default();
    // Even a straight outline can have several different colour gradients.
    opts.preserve_output_collinear = true;
    let mut overlay = FloatOverlay::new_custom(adapter.clone(), opts, Default::default(), 3 * triangles.len());
    let mut junctions = Junctions::new(triangles.iter().flatten().copied().map(DVec2::from_array).collect());
    let mut path = Vec::new();
    for tri in triangles {
        path.clear();
        let [a, b, c] = tri.map(DVec2::from_array);
        junctions.edge(a, b, Some(c), &mut path);
        junctions.edge(b, c, Some(a), &mut path);
        junctions.edge(c, a, Some(b), &mut path);
        overlay = overlay.unsafe_add_contour(&path, ShapeType::Subject);
    }
    overlay
        .overlay(OverlayRule::Union, FillRule::NonZero)
        .into_iter()
        .flatten()
        .map(|ring| ClipContour2D { points: ring.into_iter().map(|p| junctions.original(p, &adapter)).collect() })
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

impl GouraudMesh {
    pub fn new(tris: Vec<ProjectedTri2D>, bounds: [DVec2; 2]) -> Result<Self, RenderError> {
        let domain = Domain::covering(&tris, bounds);
        Self::in_domain(tris, &domain)
    }

    fn in_domain(tris: Vec<ProjectedTri2D>, domain: &Domain) -> Result<Self, RenderError> {
        let clip = outline(&tris);
        let support = domain.extend(&tris, &clip)?;
        Ok(Self { tris, clip, support })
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

#[derive(Default)]
struct Region {
    mask: Vec<usize>,
    tris: Vec<ProjectedTri2D>,
}

impl Region {
    fn finish(self, group: Paint, area: &Footprints, domain: &Domain) -> Result<GouraudRegion, RenderError> {
        let paint = match group {
            Paint::Solid(rgb) => GouraudPaint::Solid(rgb),
            Paint::Gradient(_) => GouraudPaint::Mesh(GouraudMesh::in_domain(self.tris, domain)?),
        };
        // The first paint supplies all samples within the layer clip.
        let clip = if self.mask.is_empty() && matches!(group, Paint::Solid(_)) {
            vec![domain.boundary()]
        } else {
            area.clip(group, &self.mask)
        };
        Ok(GouraudRegion { clip, paint })
    }
}

fn prepare(
    mut layer: order::CoverageLayer,
    outer: Option<&[ProjectedTri2D]>,
    bounds: [DVec2; 2],
) -> Result<GouraudLayer, RenderError> {
    let source = outer.unwrap_or(&layer.tris);
    let clip = outline(source);
    let domain = Domain::covering(source, bounds);
    let fields = colour_fields(&layer.tris, &mut layer.sources, outer);
    let layout = shading_regions::partition(&fields, &layer);
    let mut regions = BTreeMap::<_, Region>::new();
    for (tri, &paint) in fields.into_iter().zip(&layout).rev() {
        let region = regions.entry(paint).or_default();
        if matches!(paint, Paint::Gradient(_)) {
            region.tris.push(tri.clone());
        }
    }
    let paints: Vec<_> = layer.sources.iter().map(|&i| layout[i]).collect();
    let first = regions.keys().next().copied();
    for (i, &paint) in paints.iter().enumerate() {
        if Some(paint) != first {
            regions.get_mut(&paint).unwrap().mask.push(i);
        }
    }
    let area = Footprints::new(&layer.tris, &paints);
    let regions = regions.into_iter().map(|(paint, r)| r.finish(paint, &area, &domain)).collect::<Result<_, _>>()?;
    Ok(GouraudLayer { clip, regions })
}

/// Resolve opacity before partitioning along discontinuities in the RGB field.
pub fn gouraud_layers(
    tris: &[ProjectedTri2D],
    per_facet: bool,
    bounds: [DVec2; 2],
    budget: usize,
) -> Result<Vec<GouraudLayer>, RenderError> {
    order::coverage_layers(tris, !per_facet, budget)?
        .into_iter()
        .map(|visible| prepare(visible, (!per_facet).then_some(tris), bounds))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn polygon_clip_preserves_exact_vertices_and_supplies_the_boundary_colour() {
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
        let mesh = GouraudMesh::new(tris, [DVec2::splat(-25.), DVec2::splat(25.)]).unwrap();
        let contours = mesh.clip;
        assert_eq!(contours.len(), 1);
        assert_eq!(contours[0].points.len(), n);
        assert_eq!(mesh.tris.len(), orig_len);
        assert!(mesh.support.iter().all(|tri| tri.vertex_colors.map(ColorRgba::rgb8) == [c.rgb8(); 3]));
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
        let mesh = GouraudMesh::new(tris, [DVec2::splat(-25.), DVec2::splat(25.)]).unwrap();
        let contours = mesh.clip;
        assert_eq!(contours.len(), 1);
        assert_eq!(contours[0].points.len(), 4);
    }

    #[test]
    fn sample_frontmost_triangle_along_shared_edge() {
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
            "boundary must sample frontmost lit triangle color, got {sampled:?}"
        );
    }
}
