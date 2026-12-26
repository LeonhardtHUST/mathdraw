//! Convex cells in the barycentric coordinates of one source facet. A mask
//! has three projected edges and, for a crossing, a depth-equality edge.
//! Processing masks one at a time avoids a global arrangement of occluders.
use super::{Face, ProjectedTri2D, RenderError, ScreenTolerancePt, Workspace};
use glam::DVec3;

const STAGE: &str = "local depth partition";

pub(super) struct Cell {
    pub vertices: Vec<DVec3>,
    pub rank: usize,
    counted: Option<(usize, usize)>,
}

impl Cell {
    pub fn whole(work: &Workspace) -> Result<Self, RenderError> {
        let mut vertices = work.vec(STAGE, 3)?;
        vertices.extend(DVec3::AXES);
        Ok(Self { vertices, rank: 0, counted: None })
    }

    pub fn copy(&self, work: &Workspace) -> Result<Self, RenderError> {
        let mut vertices = work.vec(STAGE, self.vertices.len())?;
        vertices.extend_from_slice(&self.vertices);
        Ok(Self { vertices, ..*self })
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
    Count(usize, usize),
    Behind(usize),
}

impl Coverage {
    fn resolved(self, cell: &Cell) -> bool {
        match self {
            Self::Hidden => false,
            Self::Count(mesh, side) => cell.counted == Some((mesh, side)),
            Self::Behind(level) => cell.rank >= level,
        }
    }
}

pub(super) struct Mask {
    planes: [DVec3; 4],
    area: f64,
    coverage: Coverage,
}

impl Mask {
    pub fn new(a: &Face, b: &Face, crossing: bool, coverage: Coverage) -> Self {
        let weights = a.p.map(|q| b.bary(q));
        let edge = |k: usize| DVec3::from_array(weights.map(|w| w[k]));
        let depth = if crossing { DVec3::from_array(weights.map(|w| w.dot(b.z))) - a.z } else { DVec3::ONE };
        Self { planes: [depth, edge(0), edge(1), edge(2)], area: a.area, coverage }
    }

    fn partition(&self, src: Cell, out: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        if self.coverage.resolved(&src) {
            return work.push(STAGE, out, src);
        }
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
        let mut covered = match inside {
            Some(part) => {
                work.release(src.vertices);
                part
            }
            None => src,
        };
        match self.coverage {
            Coverage::Hidden => {
                work.release(covered.vertices);
                return Ok(());
            }
            Coverage::Count(mesh, side) => {
                covered.rank += 1;
                covered.counted = Some((mesh, side));
            }
            Coverage::Behind(level) => covered.rank = level,
        }
        work.push(STAGE, out, covered)
    }

    pub fn apply(&self, cells: &mut Vec<Cell>, scratch: &mut Vec<Cell>, work: &Workspace) -> Result<(), RenderError> {
        for cell in cells.drain(..) {
            self.partition(cell, scratch, work)?;
        }
        std::mem::swap(cells, scratch);
        Ok(())
    }
}
