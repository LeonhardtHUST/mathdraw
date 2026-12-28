//! The clip integrates coverage over a pixel, whereas a mesh supplies
//! colour at a point. Complete the field over the whole sampling domain
//! so that coverage never depends on whether that point hit a surface.
use super::{edge_colors, mix, order, ClipContour2D, ColorRgba, ProjectedTri2D, RenderError};
use crate::tolerance::ScreenTolerancePt;
use glam::{DVec2, DVec3};
use spade::{ConstrainedDelaunayTriangulation, Point2, Triangulation};
use std::collections::HashMap;

type Colours = [ColorRgba; 2];

// The normal derivative of an affine colour field is constant. Compare
// the opposite colour to the edge's linear extension at its orthogonal
// projection. Do not clamp t: the foot can lie beyond either endpoint.
fn can_extend_linearly(p: [DVec2; 3], rgb: [ColorRgba; 3], side: usize) -> bool {
    let [i, j, k] = [side, (side + 1) % 3, (side + 2) % 3];
    let (edge, arm) = (p[j] - p[i], p[k] - p[i]);
    let height = edge.perp_dot(arm).abs() / edge.length();
    let t = arm.dot(edge) / edge.length_squared();
    let colors = rgb.map(|c| DVec3::from_array(c.rgb8().map(f64::from)));
    let change = (colors[k] - colors[i].lerp(colors[j], t)).abs().max_element();
    change <= height * ScreenTolerancePt::RIM_SLOPE_RGB8_PER_PT
}

pub(super) struct Domain([DVec2; 4]);

impl Domain {
    pub(super) fn covering(tris: &[ProjectedTri2D], [min, max]: [DVec2; 2]) -> Self {
        // Include the whole viewport for any intersecting layer, even
        // a tiny island. A sample offset cannot exceed the viewport size.
        // Spanning a gap to a distant off-screen object would waste bits
        // in the mesh coordinate lattice.
        let inf = DVec2::splat(f64::INFINITY);
        let (lo, hi) = tris.iter().flat_map(|t| t.p).fold((inf, -inf), |(lo, hi), p| (lo.min(p), hi.max(p)));
        let size = max - min;
        let a = min.clamp(lo - size, lo);
        let b = max.clamp(hi, hi + size);
        Self([a, DVec2::new(b.x, a.y), b, DVec2::new(a.x, b.y)])
    }

    pub(super) fn boundary(&self) -> ClipContour2D {
        ClipContour2D { points: self.0.to_vec() }
    }

    pub(super) fn extend(
        &self,
        tris: &[ProjectedTri2D],
        clip: &[ClipContour2D],
    ) -> Result<Vec<ProjectedTri2D>, RenderError> {
        let mut boundary = Boundary::from_contours(tris, clip)?;
        let n = boundary.points.len();
        if n == 0 {
            return Ok(Vec::new());
        }
        for p in self.0 {
            let distance = |i: usize| p.distance_squared(boundary.points[i]);
            let nearest = (0..n).min_by(|&i, &j| distance(i).total_cmp(&distance(j))).unwrap();
            if boundary.points[nearest] == p {
                continue;
            }
            boundary.points.push(p);
            boundary.rgb.push(boundary.rgb[nearest]);
        }
        boundary.triangulate()
    }
}

// Keep colours on directed edges as well as vertices. Two surfaces
// touching at a single point can have different limits at that point.
#[derive(Default)]
struct Boundary {
    points: Vec<DVec2>,
    rgb: Vec<ColorRgba>,
    edges: Vec<[usize; 2]>,
    outside: HashMap<[usize; 2], Colours>,
}

impl Boundary {
    fn from_contours(tris: &[ProjectedTri2D], clip: &[ClipContour2D]) -> Result<Self, RenderError> {
        let index = order::Index::projected(tris);
        let mut ids = Vec::new();
        let mut map = HashMap::new();
        let mut field = Self::default();
        let mut vertex = |p: DVec2, c| {
            let key = p.to_array().map(|x| if x == 0. { 0 } else { x.to_bits() });
            *map.entry(key).or_insert_with(|| {
                field.points.push(p);
                field.rgb.push(c);
                field.points.len() - 1
            })
        };
        for ring in clip {
            for (&a, &b) in ring.points.iter().zip(ring.points.iter().cycle().skip(1)).filter(|(a, b)| a != b) {
                index.touching(a.min(b), a.max(b), &mut ids);
                let [ca, cb] = edge_colors(tris, &ids, a, b)?;
                let (i, j) = (vertex(a, ca), vertex(b, cb));
                field.edges.push([i, j]);
                // Both contour and face have their interior on the left.
                field.outside.insert([j, i], [cb, ca]);
            }
        }
        Ok(field)
    }

    fn triangulate(mut self) -> Result<Vec<ProjectedTri2D>, RenderError> {
        let points = self.points.iter().map(|v| Point2::new(v.x, v.y)).collect();
        let edges = std::mem::take(&mut self.edges);
        let mut conflict = false;
        let mesh =
            ConstrainedDelaunayTriangulation::<Point2<f64>>::try_bulk_load_cdt(points, edges, |_| conflict = true)
                .map_err(|_| RenderError::InvalidVisibilityRegion)?;
        if conflict || mesh.num_vertices() != self.points.len() {
            return Err(RenderError::InvalidVisibilityRegion);
        }
        let mut fill = Vec::with_capacity(mesh.num_inner_faces());
        for face in mesh.inner_faces() {
            self.emit(face.vertices().map(|v| v.index()), &mut fill);
        }
        Ok(fill)
    }

    fn emit(&self, ids: [usize; 3], fill: &mut Vec<ProjectedTri2D>) {
        let p = ids.map(|i| self.points[i]);
        let mut rgb = ids.map(|i| self.rgb[i]);
        let sides = [0, 1, 2].map(|i| self.outside.get(&[ids[i], ids[(i + 1) % 3]]).copied());
        let mut contacts = sides.into_iter().enumerate().filter_map(|(i, edge)| edge.map(|pair| (i, pair)));
        let first = contacts.next();
        let single = first.filter(|_| contacts.next().is_none());
        // A single rim fixes two endpoint colours, leaving the opposite
        // vertex free to retain the colour of its own boundary.
        if let Some((i, [x, y])) = single {
            rgb[i] = x;
            rgb[(i + 1) % 3] = y;
        }
        if first.is_none() || single.is_some_and(|(i, _)| can_extend_linearly(p, rgb, i)) {
            fill.push(ProjectedTri2D::from_display(p, rgb));
            return;
        }

        // A steep transition or competing edges need their own samples.
        // The incenter partitions a contact along its angle bisectors.
        let [a, b, c] = p;
        let [u, v, w] = [b.distance(c), c.distance(a), a.distance(b)];
        let centre = (u * a + v * b + w * c) / (u + v + w);
        let project = |i: usize, [x, y]: Colours| {
            let edge = p[(i + 1) % 3] - p[i];
            let t = (centre - p[i]).dot(edge) / edge.length_squared();
            mix(x, y, t.clamp(0., 1.) as f32)
        };
        let shared = single.map(|(side, pair)| project(side, pair));
        for i in 0..3 {
            let j = (i + 1) % 3;
            let [x, y] = sides[i].unwrap_or([rgb[i], rgb[j]]);
            let z = shared.unwrap_or_else(|| project(i, [x, y]));
            fill.push(ProjectedTri2D::from_display([p[i], p[j], centre], [x, y, z]));
        }
    }
}
