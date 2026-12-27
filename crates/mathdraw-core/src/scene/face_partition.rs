//! Convex cells in the barycentric coordinates of one source facet. A mask
//! has three projected edges and, for a crossing, a depth-equality edge.
//! Processing masks one at a time avoids a global arrangement of occluders.
use super::{Face, ProjectedTri2D, RenderError, ScreenTolerancePt, Workspace};
use glam::{DVec2, DVec3};

const STAGE: &str = "local depth partition";

pub(super) struct Cell {
    pub vertices: Vec<DVec3>,
    pub rank: usize,
}

impl Cell {
    pub fn whole(work: &Workspace) -> Result<Self, RenderError> {
        let mut vertices = work.vec(STAGE, 3)?;
        vertices.extend(DVec3::AXES);
        Ok(Self { vertices, rank: 0 })
    }

    fn cut(&self, plane: DVec3, work: &Workspace) -> Result<Self, RenderError> {
        // A line introduces at most one extra vertex on either convex side.
        let mut vertices = work.vec(STAGE, self.vertices.len() + 1)?;
        let mut prev = *self.vertices.last().unwrap();
        let mut a = prev.dot(plane);
        for &q in &self.vertices {
            let b = q.dot(plane);
            for point in crate::geometry::clip::clipped_edge(prev, q, a, b) {
                work.push(STAGE, &mut vertices, point)?;
            }
            (prev, a) = (q, b);
        }
        Ok(Self { vertices, ..*self })
    }

    fn has_area(&self, area: f64) -> bool {
        if self.vertices.len() < 3 {
            return false;
        }
        let a = self.vertices[0];
        let ratio =
            self.vertices[1..].windows(2).map(|w| (w[0] - a).truncate().perp_dot((w[1] - a).truncate())).sum::<f64>();
        (ratio * area).abs() > ScreenTolerancePt::TRI_DOUBLE_AREA_MIN_PT2
    }

    pub fn triangles(&self, src: &ProjectedTri2D, f: &Face) -> impl Iterator<Item = ProjectedTri2D> + '_ {
        let src = src.clone();
        let f = *f;
        let a = self.vertices[0];
        self.vertices[1..].windows(2).filter_map(move |edge| {
            let ws = [a, edge[0], edge[1]];
            let p = ws.map(|w| f.at(w));
            let area = (p[1] - p[0]).perp_dot(p[2] - p[0]);
            if area.abs() <= ScreenTolerancePt::TRI_DOUBLE_AREA_MIN_PT2 {
                return None;
            }
            let depth_key = DVec3::from_array(ws.map(|w| w.dot(f.z)));
            let depth = depth_key.to_array().map(|z| if z > 0. { z.recip() } else { -z }).iter().sum::<f64>() / 3.;
            let [a, b, c] = src.vertex_colors;
            let vertex_colors = ws.map(|w| {
                let channel = |x, y, z| w.as_vec3().dot(glam::Vec3::new(x, y, z)).clamp(0., 1.);
                crate::ColorRgba::new(channel(a.r, b.r, c.r), channel(a.g, b.g, c.g), channel(a.b, b.b, c.b), a.a)
            });
            Some(ProjectedTri2D { p, depth, depth_key, vertex_colors, ..src.clone() })
        })
    }
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Coverage {
    Hidden,
    Facets,
    Sheet(usize, usize),
    Behind(usize),
}

pub(super) struct Mask {
    planes: [DVec3; 4],
    area: f64,
}

impl Mask {
    pub fn new(a: &Face, b: &Face, crossing: bool) -> Self {
        let weights = a.p.map(|q| b.bary(q));
        let edge = |k: usize| DVec3::from_array(weights.map(|w| w[k]));
        let depth = if crossing { DVec3::from_array(weights.map(|w| w.dot(b.z))) - a.z } else { DVec3::ONE };
        Self { planes: [depth, edge(0), edge(1), edge(2)], area: a.area }
    }

    fn partition(&self, src: Cell, out: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        let start = out.len();
        let mut inside: Option<Cell> = None;
        for plane in self.planes {
            let part = inside.as_ref().unwrap_or(&src);
            if part.vertices.iter().all(|p| p.dot(plane) >= 0.) {
                continue;
            }
            let next = part.cut(plane, work)?;
            if !next.has_area(self.area) {
                // The mask misses this cell. Roll back auxiliary partitions.
                for tmp in out.drain(start..) {
                    work.release(tmp.vertices);
                }
                work.release(next.vertices);
                if let Some(tmp) = inside {
                    work.release(tmp.vertices);
                }
                return work.push(STAGE, out, src);
            }
            let outside = part.cut(-plane, work)?;
            if outside.has_area(self.area) {
                work.push(STAGE, out, outside)?;
            } else {
                work.release(outside.vertices);
            }
            if let Some(tmp) = inside.replace(next) {
                work.release(tmp.vertices);
            }
        }
        if let Some(inner) = inside {
            work.release(inner.vertices);
        }
        work.release(src.vertices);
        Ok(())
    }

    pub fn apply(&self, cells: &mut Vec<Cell>, scratch: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        for cell in cells.drain(..) {
            self.partition(cell, scratch, work)?;
        }
        std::mem::swap(cells, scratch);
        Ok(())
    }
}

/// Each front-facing footprint is oriented counterclockwise, irrespective
/// of the material side. Opposite edges make no net change to the number
/// of coverings, even when hundreds of facets tile a single sheet.
#[derive(Clone, Copy)]
struct Boundary {
    scope: Coverage,
    a: DVec2,
    b: DVec2,
    weight: isize,
}

impl Boundary {
    fn key(self) -> (Coverage, [u64; 2], [u64; 2]) {
        (self.scope, self.a.to_array().map(f64::to_bits), self.b.to_array().map(f64::to_bits))
    }

    fn winding(self, p: DVec2) -> isize {
        let side = (self.b - self.a).perp_dot(p - self.a);
        if self.a.y <= p.y && p.y < self.b.y && side > 0. {
            self.weight
        } else if self.b.y <= p.y && p.y < self.a.y && side < 0. {
            -self.weight
        } else {
            0
        }
    }

    fn cut(self, src: &Face, cells: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        let plane = DVec3::from_array(src.p.map(|p| (self.b - self.a).perp_dot(p - self.a)));
        if plane.min_element() >= 0. || plane.max_element() <= 0. {
            return Ok(());
        }

        for i in 0..cells.len() {
            let c = &cells[i];
            if !c.crossed_by(src, self, plane) {
                continue;
            }
            let left = c.cut(plane, work)?;
            let right = c.cut(-plane, work)?;
            if !left.has_area(src.area) || !right.has_area(src.area) {
                work.release(left.vertices);
                work.release(right.vertices);
                continue;
            }
            work.release(std::mem::replace(&mut cells[i], left).vertices);
            work.push(STAGE, cells, right)?;
        }
        Ok(())
    }
}

impl Cell {
    // Intersect the line with the cell and compare its chord with the
    // finite edge. Tiny edges in an already clipped cell can have poorly
    // conditioned normals, so use the original cutting plane throughout.
    fn crossed_by(&self, src: &Face, edge: Boundary, plane: DVec3) -> bool {
        let d = edge.b - edge.a;
        let along = |v| d.dot(src.at(v) - edge.a);
        let mut lo = f64::INFINITY;
        let mut hi = f64::NEG_INFINITY;
        let mut prev = *self.vertices.last().unwrap();
        let mut a = prev.dot(plane);
        for &q in &self.vertices {
            let b = q.dot(plane);
            if b == 0. || (b < 0.) != (a < 0.) {
                let t = along(if b == 0. { q } else { prev.lerp(q, a / (a - b)) });
                lo = lo.min(t);
                hi = hi.max(t);
            }
            (prev, a) = (q, b);
        }
        lo < d.length_squared() && hi > 0. && lo < hi
    }
}

#[derive(Default)]
pub(super) struct Ranks {
    edges: Vec<Boundary>,
}

impl Ranks {
    pub fn include(
        &mut self,
        src: &Face,
        other: &Face,
        crossing: bool,
        scope: Coverage,
        work: &Workspace,
    ) -> Result<(), RenderError> {
        // Until the two depths exchange order the entire blocker applies.
        // Compute crossing points from the same endpoint on both neighbours.
        let dz = if crossing { std::array::from_fn(|k| other.z[k] - src.bary(other.p[k]).dot(src.z)) } else { [1.; 3] };
        let mut ring = [DVec2::ZERO; 4];
        let mut n = 0;
        for (i, j) in [(2, 0), (0, 1), (1, 2)] {
            if dz[i] < 0. && dz[j] > 0. || dz[i] > 0. && dz[j] < 0. {
                let (u, v) = if dz[i] > 0. { (i, j) } else { (j, i) };
                ring[n] = other.p[u].lerp(other.p[v], dz[u] / (dz[u] - dz[v]));
                n += 1;
            }
            if dz[j] >= 0. {
                ring[n] = other.p[j];
                n += 1;
            }
        }
        if n < 3 {
            return Ok(());
        }
        let mut a = ring[n - 1];
        for &b in &ring[..n] {
            let swap = a.to_array() > b.to_array();
            let weight = if swap == (other.area < 0.) { 1 } else { -1 };
            let (p, q) = if swap { (b, a) } else { (a, b) };
            work.push(STAGE, &mut self.edges, Boundary { scope, a: p, b: q, weight })?;
            a = b;
        }
        Ok(())
    }

    pub fn assign(mut self, src: &Face, cells: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        self.edges.sort_unstable_by_key(|e| e.key());
        self.edges.dedup_by(|b, a| {
            if a.key() != b.key() {
                return false;
            }
            a.weight += b.weight;
            true
        });
        self.edges.retain(|e| e.weight != 0);
        let whole = cells.len() == 1 && cells[0].vertices == DVec3::AXES;
        for edge in &self.edges {
            edge.cut(src, cells, work)?;
        }
        // Coverage is constant per cell. The centroid is strictly inside.
        for cell in &mut *cells {
            let p = src.at(cell.vertices.iter().sum::<DVec3>() / cell.vertices.len() as f64);
            for group in self.edges.chunk_by(|a, b| a.scope == b.scope) {
                let count = group.iter().map(|e| e.winding(p)).sum::<isize>().unsigned_abs();
                if count == 0 {
                    continue;
                }
                match group[0].scope {
                    Coverage::Facets => cell.rank += count,
                    Coverage::Sheet(..) => cell.rank += 1,
                    Coverage::Behind(level) => cell.rank = cell.rank.max(level),
                    Coverage::Hidden => unreachable!(),
                }
            }
        }
        work.release(self.edges);
        // Several overlapping facets may belong to the same sheet. If its
        // coverage never changed, discard the cuts introduced by its edges.
        if whole && cells.len() > 1 && cells.iter().all(|cell| cell.rank == cells[0].rank) {
            let rank = cells[0].rank;
            for cell in cells.drain(..) {
                work.release(cell.vertices);
            }
            cells.push(Cell { rank, ..Cell::whole(work)? });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_shared_cut_vertex_does_not_hide_the_next_crossing() {
        let work = Workspace::new(usize::MAX, 1);
        let source = Face::new([DVec2::X, DVec2::Y, DVec2::ZERO], DVec3::ZERO);
        let mut cell = Cell::whole(&work).unwrap();
        // Three boundaries meet at (0.3, 0.3). Their intersections can
        // differ by one ULP, giving an unreliable normal at this corner.
        for (dx, dy) in [(1., 6.), (4., 2.), (1., 1.)] {
            let plane = DVec3::new(dx, dy, 0.) - DVec3::splat(dx * 0.3 + dy * 0.3);
            cell = cell.cut(plane, &work).unwrap();
        }
        let cut = Boundary { scope: Coverage::Facets, a: DVec2::new(0.2, 0.), b: DVec2::new(0.2, 1.), weight: 1 };
        let mut cells = vec![cell];
        cut.cut(&source, &mut cells, &work).unwrap();
        assert_eq!(cells.len(), 2, "a vertical edge crosses the cell at x = 0.2");
        for cell in cells {
            assert!(
                cell.vertices.iter().all(|p| p.x <= 0.2 + f64::EPSILON)
                    || cell.vertices.iter().all(|p| p.x >= 0.2 - f64::EPSILON)
            );
        }
    }
}
