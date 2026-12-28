//! Partition the visible triangulation along jumps in its piecewise affine RGB field.
use super::{mix, ProjectedTri2D};
use crate::scene::{
    order::{CoverageLayer, Index},
    tri_bbox_2d,
};
use crate::tolerance::{seam, ScreenTolerancePt};
use glam::DVec2;
use std::cmp::Reverse;
use std::collections::VecDeque;

/// A triangle edge with the interior on its left.
struct Edge {
    start: DVec2,
    end: DVec2,
    colors: [crate::ColorRgba; 2],
}

impl Edge {
    fn of(t: &ProjectedTri2D) -> [Self; 3] {
        let [a, b, c] = t.p;
        let ccw = (b - a).perp_dot(c - a) > 0.;
        [(0, 1), (1, 2), (2, 0)].map(|(i, j)| {
            let (i, j) = if ccw { (i, j) } else { (j, i) };
            Self { start: t.p[i], end: t.p[j], colors: [t.vertex_colors[i], t.vertex_colors[j]] }
        })
    }

    fn rgb(&self, t: f64) -> glam::Vec3 {
        let c = mix(self.colors[0], self.colors[1], t.clamp(0., 1.) as f32);
        glam::Vec3::new(c.r, c.g, c.b)
    }

    // A clipped neighbour can cover just part of this edge. Two linear
    // interpolants agree on that interval iff they agree at both ends.
    fn contact(&self, other: &Self) -> Option<(bool, f64)> {
        let eps = ScreenTolerancePt::CONTOUR_SNAP_PT;
        let delta = self.end - self.start;
        let len = delta.length();
        if len <= eps {
            return None;
        }
        let dir = delta / len;
        let (p, q) = (other.start - self.start, other.end - self.start);
        if dir.perp_dot(p).abs().max(dir.perp_dot(q).abs()) > eps {
            return None;
        }
        let (x, y) = (dir.dot(p), dir.dot(q));
        let (lo, hi) = (y.max(0.), x.min(len));
        if hi - lo <= eps {
            return None;
        }
        let continuous = [lo, hi].into_iter().all(|s| {
            let diff = self.rgb(s / len) - other.rgb((s - x) / (y - x));
            diff.abs().max_element() < seam::GOURAUD_RGB_STEP
        });
        Some((continuous, hi - lo))
    }
}

#[derive(Default)]
struct Region {
    faces: Vec<usize>,
    // Original face IDs remain valid when their region is merged.
    conflicts: Vec<usize>,
}

struct Adjacency {
    regions: Vec<Region>,
    smooth: Vec<Vec<usize>>,
    links: Vec<(usize, usize, f64)>,
}

impl Adjacency {
    // Construct adjacency on the original colour fields. An occluder
    // can hide their common edge without changing its interpolation.
    fn new(fields: &[&ProjectedTri2D], index: &Index) -> Self {
        let count = fields.len();
        let mut graph = Self {
            regions: (0..count).map(|i| Region { faces: vec![i], ..Default::default() }).collect(),
            smooth: vec![vec![]; count],
            links: vec![],
        };
        let mut polygon = Vec::new();
        neighbours(fields, index, 0., |i, j| {
            if index.overlaps(i, j, &mut polygon) {
                graph.connect(j, i, false, 0.);
                return;
            }
            let edges = Edge::of(fields[i]);
            let neighbour = Edge::of(fields[j]);
            let contact = edges.iter().find_map(|a| neighbour.iter().find_map(|b| a.contact(b)));
            if let Some((continuous, len)) = contact {
                graph.connect(j, i, continuous, len);
            }
        });
        graph
    }

    fn connect(&mut self, i: usize, j: usize, continuous: bool, len: f64) {
        if continuous {
            self.links.push((i, j, len));
            self.smooth[i].push(j);
            self.smooth[j].push(i);
        } else {
            self.regions[i].conflicts.push(j);
            self.regions[j].conflicts.push(i);
        }
    }

    // A smooth sheet can reconnect around the end of an occluding fold.
    // Grow out from the two sides of jumps first so the unavoidable cut
    // through the smooth interior stays away from the sharp boundary.
    fn distances(&self) -> Vec<usize> {
        let mut dist = vec![usize::MAX; self.regions.len()];
        let mut queue = VecDeque::new();
        for (i, region) in self.regions.iter().enumerate() {
            if !region.conflicts.is_empty() {
                dist[i] = 0;
                queue.push_back(i);
            }
        }
        while let Some(i) = queue.pop_front() {
            for &j in &self.smooth[i] {
                if dist[j] == usize::MAX {
                    dist[j] = dist[i] + 1;
                    queue.push_back(j);
                }
            }
        }
        dist
    }

    fn merge(&mut self, ids: &mut [usize], i: usize, j: usize) {
        let (mut a, mut b) = (ids[i], ids[j]);
        if a == b {
            return;
        }
        if self.regions[a].faces.len() < self.regions[b].faces.len() {
            std::mem::swap(&mut a, &mut b);
        }
        if self.regions[b].conflicts.iter().any(|&k| ids[k] == a) {
            return;
        }
        let mut src = std::mem::take(&mut self.regions[b]);
        for &k in &src.faces {
            ids[k] = a;
        }
        self.regions[a].faces.append(&mut src.faces);
        self.regions[a].conflicts.append(&mut src.conflicts);
    }

    fn merge_continuous(&mut self) -> Vec<usize> {
        let mut ids: Vec<_> = (0..self.regions.len()).collect();
        let mut links = std::mem::take(&mut self.links);
        if self.regions.iter().any(|r| !r.conflicts.is_empty()) {
            let dist = self.distances();
            links.sort_unstable_by(|&(i, j, l), &(a, b, r)| {
                let key = |i: usize, j: usize| (dist[i].max(dist[j]), dist[i].min(dist[j]));
                key(i, j).cmp(&key(a, b)).then_with(|| r.total_cmp(&l)).then((i, j).cmp(&(a, b)))
            });
        }
        self.smooth.clear();
        for (i, j, _) in links {
            self.merge(&mut ids, i, j);
        }
        ids
    }

    // Fix the relative order of conflicting fields and the paint that
    // covers the complete layer. Constant colours use paths after the meshes.
    fn gradient_order(&self, ids: &[usize], uniform: &[Option<[u8; 3]>]) -> Vec<Vec<usize>> {
        let mut order: Vec<_> = (0..ids.len()).filter(|&i| ids[i] == i && uniform[i].is_none()).collect();
        order.sort_unstable_by_key(|&i| Reverse((self.regions[i].faces.len(), i)));
        let mut levels: Vec<Vec<usize>> = Vec::new();
        let mut rank = vec![None; ids.len()];
        let mut blocked = Vec::new();
        for i in order {
            // A region ID timestamps the marks, so each edge is visited once.
            for slot in self.regions[i].conflicts.iter().filter_map(|&j| rank[ids[j]]) {
                blocked[slot] = i;
            }
            let slot = blocked.iter().position(|&owner| owner != i).unwrap_or(levels.len());
            if slot == levels.len() {
                levels.push(Vec::new());
                blocked.push(usize::MAX);
            }
            levels[slot].push(i);
            rank[i] = Some(slot);
        }
        levels
    }

    fn fields(self, ids: Vec<usize>, uniform: &[Option<[u8; 3]>], layer: &CoverageLayer) -> Vec<Paint> {
        let levels = self.gradient_order(&ids, uniform);
        let mut paint: Vec<_> = uniform.iter().map(|c| c.map_or(Paint::Gradient(0), Paint::Solid)).collect();
        if levels.len() > 1 {
            let extents = Extent::visible(layer, &ids);
            self.place_gradients(&ids, levels, &extents, &mut paint);
        }
        ids.into_iter().map(|i| paint[i]).collect()
    }

    // Schedule backwards. A field must precede all its already placed
    // neighbours. Within a level, place the most constrained fields first.
    // Positions count from one at the end of the paint sequence, zero
    // denotes an unplaced field (including the full-layer base).
    fn place_gradients(&self, ids: &[usize], levels: Vec<Vec<usize>>, extents: &[Extent], paint: &mut [Paint]) {
        let mut positions = vec![0; ids.len()];
        let mut batches = Vec::new();
        for level in levels.into_iter().skip(1).rev() {
            let mut ready: Vec<_> = level
                .into_iter()
                .map(|i| {
                    let after = self.regions[i].conflicts.iter().map(|&j| positions[ids[j]]).max().unwrap_or(0);
                    (after, i)
                })
                .collect();
            ready.sort_unstable_by(|&(a, i), &(b, j)| {
                b.cmp(&a).then_with(|| extents[j].area().total_cmp(&extents[i].area())).then(j.cmp(&i))
            });
            for (after, i) in ready {
                positions[i] = extents[i].place(&mut batches, after) + 1;
            }
        }
        for (i, pos) in positions.into_iter().enumerate().filter(|&(_, p)| p != 0) {
            paint[i] = Paint::Gradient(batches.len() + 1 - pos);
        }
    }
}

// Measure only the pieces that reach the local clip. Hidden parts of a
// source triangle still provide colour but do not enlarge the device mask.
#[derive(Clone, Copy)]
struct Extent {
    lo: DVec2,
    hi: DVec2,
}

impl Extent {
    fn visible(layer: &CoverageLayer, ids: &[usize]) -> Vec<Self> {
        let inf = DVec2::splat(f64::INFINITY);
        let mut bounds = vec![Self { lo: inf, hi: -inf }; ids.len()];
        for (tri, &source) in layer.tris.iter().zip(&layer.sources) {
            let (lo, hi) = tri_bbox_2d(&tri.p);
            let region = &mut bounds[ids[source]];
            *region = region.union(Self { lo, hi });
        }
        bounds
    }

    fn union(self, other: Self) -> Self {
        Self { lo: self.lo.min(other.lo), hi: self.hi.max(other.hi) }
    }

    fn area(self) -> f64 {
        (self.hi - self.lo).element_product()
    }

    fn place(self, batches: &mut Vec<Self>, start: usize) -> usize {
        let growth = |b: Self| b.union(self).area() - b.area();
        let mut cost = self.area() + ScreenTolerancePt::SHADING_SETUP_PT2;
        let mut index = batches.len();
        for (j, &b) in batches.iter().enumerate().skip(start) {
            let extra = growth(b);
            if extra < cost {
                (index, cost) = (j, extra);
            }
        }
        if index == batches.len() {
            batches.push(self);
        } else {
            batches[index] = batches[index].union(self);
        }
        index
    }
}

/// The BVH has already tested the coordinate axes. The three edge normals
/// of each triangle complete the separating-axis test for square dilation.
fn separated(a: &ProjectedTri2D, b: &ProjectedTri2D, clearance: f64) -> bool {
    Edge::of(a).iter().any(|e| {
        let v = e.end - e.start;
        let pad = clearance * (v.x.abs() + v.y.abs());
        b.p.iter().all(|&p| v.perp_dot(p - e.start) < -pad)
    })
}

fn neighbours(fields: &[&ProjectedTri2D], index: &Index, width: f64, mut visit: impl FnMut(usize, usize)) {
    let pad = DVec2::splat(width);
    let mut hits = Vec::new();
    for (i, t) in fields.iter().enumerate() {
        let (lo, hi) = tri_bbox_2d(&t.p);
        index.touching(lo - pad, hi + pad, &mut hits);
        for &j in hits.iter().take_while(|&&j| j < i) {
            visit(i, j);
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Paint {
    Gradient(usize),
    Solid([u8; 3]),
}

pub(super) fn partition(fields: &[&ProjectedTri2D], layer: &CoverageLayer) -> Vec<Paint> {
    let index = Index::projected(fields.iter().copied());
    let mut graph = Adjacency::new(fields, &index);
    let ids = graph.merge_continuous();
    // Compare every vertex of the component in the output colour space.
    // Pairwise continuity alone cannot exclude a gradual change in RGB.
    let uniform: Vec<_> = graph
        .regions
        .iter()
        .map(|region| {
            let first = *region.faces.first()?;
            let rgb = fields[first].vertex_colors[0].rgb8();
            region.faces.iter().all(|&i| fields[i].vertex_colors.map(crate::ColorRgba::rgb8) == [rgb; 3]).then_some(rgb)
        })
        .collect();
    if ids.iter().any(|&v| v != ids[0]) {
        separate_supports(&mut graph, fields, &index, &ids, &uniform);
    }
    graph.fields(ids, &uniform, layer)
}

fn separate_supports(
    graph: &mut Adjacency,
    fields: &[&ProjectedTri2D],
    index: &Index,
    ids: &[usize],
    uniform: &[Option<[u8; 3]>],
) {
    // Keep two distinct gradients out of the same field where the
    // neighbouring paint masks can overlap.
    let gap = 2. * ScreenTolerancePt::PAINT_OVERLAP_PT;
    neighbours(fields, index, gap, |i, j| {
        let (a, b) = (ids[i], ids[j]);
        if a == b || uniform[a].is_some() || uniform[b].is_some() {
            return;
        }
        if separated(fields[i], fields[j], gap) || separated(fields[j], fields[i], gap) {
            return;
        }
        graph.regions[a].conflicts.push(j);
        graph.regions[b].conflicts.push(i);
    });
}
