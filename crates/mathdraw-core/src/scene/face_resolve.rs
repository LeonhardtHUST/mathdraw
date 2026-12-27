//! Paint opaque matter continuously. A transparent face contributes only
//! where it lies in front of every opaque blocker on the same ray.
use super::face_order::Components;
use super::face_partition::{Cell, Coverage, Mask, Ranks};
use super::face_pool::Node;
use super::{profile, ProjectedMesh2D, ProjectedTri2D, RenderError, Workspace};
use crate::TransparencyMode;
use glam::DVec3;
use std::cmp::Reverse;

// Larger levels paint first. A change of transparent coverage never
// introduces a cut into a continuous opaque field.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Level {
    Glass(usize),
    Opaque(usize),
}

pub(super) struct Piece {
    pub source: usize,
    pub fragment: Option<usize>,
    pub level: Level,
}

pub(super) struct Schedule {
    pub pieces: Vec<Piece>,
    pub fragments: Vec<ProjectedTri2D>,
}

struct Solver<'a> {
    nodes: &'a [Node],
    meshes: &'a [ProjectedMesh2D],
    components: &'a Components,
    work: &'a Workspace,
    plan: Schedule,
    farthest: Vec<usize>,
}

impl Solver<'_> {
    fn scope(&self, i: usize) -> (usize, usize) {
        let n = &self.nodes[i];
        let side = match self.meshes[n.mesh].material.transparency {
            TransparencyMode::WholeObjectGroup => 0,
            TransparencyMode::PerSheetGroup => usize::from(n.front),
            TransparencyMode::PerFacet => i,
        };
        (n.mesh, side)
    }

    fn paint_key(&self, i: usize) -> (usize, bool, Reverse<usize>, usize) {
        let n = &self.nodes[i];
        let mix = n.glass && self.meshes[n.mesh].material.transparency == TransparencyMode::PerFacet;
        (n.mesh, n.front || mix, Reverse(self.components.start[i]), i)
    }

    fn coverage(&self, i: usize, j: usize) -> Option<Coverage> {
        let (a, b) = (&self.nodes[i], &self.nodes[j]);
        if a.glass != b.glass {
            return a.glass.then_some(Coverage::Hidden);
        }
        // Different components already have a consistent back-to-front order.
        if self.components.start[i] != self.components.start[j] {
            return None;
        }
        if !a.glass {
            return (self.paint_key(j) < self.paint_key(i)).then_some(Coverage::Hidden);
        }
        if self.scope(i) == self.scope(j) {
            return Some(Coverage::Hidden);
        }
        if self.meshes[b.mesh].material.transparency == TransparencyMode::PerFacet {
            return Some(Coverage::Facets);
        }
        let (m, s) = self.scope(j);
        Some(Coverage::Sheet(m, s))
    }

    fn blockers(&self, i: usize) -> Result<Vec<(Coverage, usize)>, RenderError> {
        let mut out = Vec::new();
        for &j in &self.nodes[i].nearer {
            if let Some(cover) = self.coverage(i, j) {
                self.work.push("local occluders", &mut out, (cover, j))?;
            }
        }
        // Group equal opacity scopes. Process nearby blockers first to
        // discard hidden cells before spending work on distant intersections.
        out.sort_unstable_by(|a, b| {
            a.0.cmp(&b.0)
                .then_with(|| {
                    let z = |i: usize| self.nodes[i].triangle(self.meshes).depth_key.max_element();
                    z(b.1).total_cmp(&z(a.1))
                })
                .then(a.cmp(b))
        });
        Ok(out)
    }

    fn partition(&self, i: usize, list: Vec<(Coverage, usize)>) -> Result<Vec<Cell>, RenderError> {
        let a = self.nodes[i].face(self.meshes);
        let cell = Cell::whole(self.work)?;
        let mut ranks = Ranks::default();
        let mut cells = self.work.vec("local cells", 1)?;
        cells.push(cell);
        let mut scratch = Vec::new();
        for &(cover, j) in &list {
            let b = &self.nodes[j];
            let crossing = b.nearer.binary_search(&i).is_ok();
            let face = b.face(self.meshes);
            if cover == Coverage::Hidden {
                Mask::new(&a, &face, crossing).apply(&mut cells, &mut scratch, self.work)?;
            } else {
                ranks.include(&a, &face, crossing, cover, self.work)?;
            }
            if cells.is_empty() {
                break;
            }
        }
        self.work.release(scratch);
        self.work.release(list);
        ranks.assign(&a, &mut cells, self.work)?;
        Ok(cells)
    }

    fn emit(&mut self, i: usize, level: Level, cell: Option<&Cell>) -> Result<(), RenderError> {
        let stage = "paint sequence";
        let Some(cell) = cell.filter(|c| c.vertices != DVec3::AXES) else {
            return self.work.push(stage, &mut self.plan.pieces, Piece { source: i, level, fragment: None });
        };
        let n = &self.nodes[i];
        for t in cell.triangles(n.triangle(self.meshes), &n.face(self.meshes)) {
            let fragment = Some(self.plan.fragments.len());
            self.work.push("visible fragments", &mut self.plan.fragments, t)?;
            self.work.fragments.set(self.plan.fragments.len());
            self.work.push(stage, &mut self.plan.pieces, Piece { source: i, level, fragment })?;
        }
        Ok(())
    }

    fn resolve(&mut self, i: usize, first: usize) -> Result<(), RenderError> {
        let glass = self.nodes[i].glass;
        let level = |rank| if glass { Level::Glass(rank) } else { Level::Opaque(rank) };
        self.farthest[i] = first;
        let blockers = self.blockers(i)?;
        if blockers.is_empty() {
            return self.emit(i, level(first), None);
        }
        let mut cells = self.partition(i, blockers)?;
        for cell in cells.drain(..) {
            let rank = first + cell.rank;
            self.farthest[i] = self.farthest[i].max(rank);
            self.emit(i, level(rank), Some(&cell))?;
            self.work.release(cell.vertices);
        }
        self.work.release(cells);
        Ok(())
    }

    fn first_layer(&self, i: usize) -> usize {
        let a = &self.nodes[i];
        a.nearer
            .iter()
            .copied()
            .filter(|&j| a.glass == self.nodes[j].glass && self.components.start[i] != self.components.start[j])
            .map(|j| {
                let b = &self.nodes[j];
                // Opaque faces of a single mesh are already ordered back then front.
                let split = a.glass || a.mesh != b.mesh || a.front && !b.front;
                self.farthest[j] + usize::from(split)
            })
            .max()
            .unwrap_or(0)
    }

    fn solve(&mut self) -> Result<(), RenderError> {
        for group in self.components.ranges() {
            let first = group.iter().map(|&i| self.first_layer(i)).max().unwrap_or(0);
            for &i in group {
                self.resolve(i, first)?;
            }
        }
        Ok(())
    }
}

pub(super) fn schedule(
    nodes: &[Node],
    meshes: &[ProjectedMesh2D],
    components: &Components,
    work: &Workspace,
    prof: &mut Option<profile::VisibilityProfile>,
) -> Result<Schedule, RenderError> {
    let mut farthest = work.vec("paint levels", nodes.len())?;
    farthest.resize(nodes.len(), 0);
    let plan = Schedule { pieces: work.vec("paint sequence", nodes.len())?, fragments: Vec::new() };
    let mut solver = Solver { nodes, meshes, components, work, plan, farthest };
    if let Some(p) = prof {
        for group in components.ranges().filter(|g| g.len() > 1) {
            p.face_scc_count += 1;
            p.max_face_scc_tris = p.max_face_scc_tris.max(group.len());
            p.cycle_faces += group.len();
        }
    }
    solver.solve()?;
    let mut pieces = std::mem::take(&mut solver.plan.pieces);
    pieces.sort_unstable_by_key(|p| (Reverse(p.level), solver.paint_key(p.source), p.fragment));
    solver.plan.pieces = pieces;
    work.release(solver.farthest);
    Ok(solver.plan)
}
