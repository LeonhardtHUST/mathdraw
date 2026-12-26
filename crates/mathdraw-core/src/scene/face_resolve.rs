//! A compositing pass separates two possible positions of opaque paint.
//! Only an inversion in the projected overlap can require a geometric cut.
use super::face_order::Components;
use super::face_partition::{Cell, Coverage, Mask};
use super::face_pool::Node;
use super::{profile, Face, ProjectedMesh2D, ProjectedTri2D, RenderError, Workspace};
use crate::TransparencyMode;
use glam::DVec3;
use std::cmp::Reverse;
use std::ops::Range;

// Even slots contain opaque paint, odd slots apply opacity once.
// Batch changes within an opaque slot never split a sheet of glass.
#[derive(Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord)]
pub(super) struct Level {
    layer: usize,
    batch: usize,
}

pub(super) struct Piece {
    pub source: usize,
    pub fragment: Option<usize>,
    pub level: Level,
}

pub(super) struct Schedule {
    pub pieces: Vec<Piece>,
    pub fragments: Vec<ProjectedTri2D>,
    pub sheets: Vec<Sheet>,
}

#[derive(Clone, Copy, Default)]
pub(super) struct Sheet {
    ahead: bool,
    behind: bool,
    reverse: bool,
}

impl Sheet {
    pub fn split(&self) -> bool {
        self.reverse || self.ahead && self.behind
    }
}

fn sheets(nodes: &[Node], count: usize, work: &Workspace) -> Result<Vec<Sheet>, RenderError> {
    let mut sheets = work.vec("sheet directions", count)?;
    sheets.resize(count, Sheet::default());
    for a in nodes {
        for &j in &a.nearer {
            let b = &nodes[j];
            if a.mesh != b.mesh {
                sheets[a.mesh].behind = true;
                sheets[b.mesh].ahead = true;
            } else if a.front && !b.front {
                sheets[a.mesh].reverse = true;
            }
        }
    }
    Ok(sheets)
}

#[derive(Clone)]
struct Placement {
    first: usize,
    last: usize,
    batch: usize,
    pieces: Range<usize>,
}

impl Placement {
    fn new() -> Self {
        Self { first: 0, last: usize::MAX, batch: 0, pieces: 0..0 }
    }
}

type Blocker = (Coverage, usize, Option<usize>);

struct Solver<'a> {
    nodes: &'a [Node],
    meshes: &'a [ProjectedMesh2D],
    components: &'a Components,
    work: &'a Workspace,
    plan: Schedule,
    at: Vec<Placement>,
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
        if a.glass {
            if self.components.start[i] != self.components.start[j] {
                return None;
            }
            let (m, s) = self.scope(j);
            return Some(if self.scope(i) == (m, s) { Coverage::Hidden } else { Coverage::Count(m, s) });
        }
        if b.glass {
            let p = &self.at[i];
            return (p.first < p.last && self.at[j].last >= p.first).then_some(Coverage::Behind(0));
        }
        let front = (self.at[i].first, self.at[i].batch);
        let back = (self.at[j].last, self.at[j].batch);
        (front < back || front == back && self.paint_key(j) < self.paint_key(i)).then_some(Coverage::Hidden)
    }

    fn blockers(&self, i: usize) -> Result<Vec<Blocker>, RenderError> {
        let mut out = Vec::new();
        let stage = "local occluders";
        for &j in &self.nodes[i].nearer {
            let Some(cover) = self.coverage(i, j) else { continue };
            if let Coverage::Behind(_) = cover {
                for p in &self.plan.pieces[self.at[j].pieces.clone()] {
                    self.work.push(stage, &mut out, (Coverage::Behind(p.level.layer + 1), j, p.fragment))?;
                }
            } else {
                self.work.push(stage, &mut out, (cover, j, None))?;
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

    fn apply(&self, i: usize, list: &[Blocker], cell: Cell) -> Result<Vec<Cell>, RenderError> {
        let a = self.nodes[i].face(self.meshes);
        let mut cells = self.work.vec("local cells", 1)?;
        cells.push(cell);
        let mut scratch = Vec::new();
        for &(cover, j, fragment) in list {
            let b = &self.nodes[j];
            let crossing = b.nearer.binary_search(&i).is_ok();
            let face = fragment.map_or_else(
                || b.face(self.meshes),
                |k| {
                    let t = &self.plan.fragments[k];
                    Face::new(t.p, t.depth_key)
                },
            );
            Mask::new(&a, &face, crossing, cover).apply(&mut cells, &mut scratch, self.work)?;
            if cells.is_empty() {
                break;
            }
        }
        self.work.release(scratch);
        Ok(cells)
    }

    // A triangulated sheet is one opacity operation. Discard the auxiliary
    // cuts through a convex cell whenever the entire cell gets the same rank.
    fn assign_ranks(&self, i: usize, list: &[Blocker], cells: Vec<Cell>) -> Result<Vec<Cell>, RenderError> {
        if list.is_empty() {
            return Ok(cells);
        }
        let mut out = self.work.vec("ranked cells", cells.len())?;
        let mut cells = cells;
        for mut cell in cells.drain(..) {
            let mut parts = self.apply(i, list, cell.copy(self.work)?)?;
            if let Some(rank) = parts.first().map(|p| p.rank).filter(|&r| parts.iter().all(|p| p.rank == r)) {
                cell.rank = rank;
                self.work.push("ranked cells", &mut out, cell)?;
                for part in parts.drain(..) {
                    self.work.release(part.vertices);
                }
            } else {
                self.work.release(cell.vertices);
                self.work.append("ranked cells", &mut out, parts)?;
                continue;
            }
            self.work.release(parts);
        }
        self.work.release(cells);
        Ok(out)
    }

    fn partition(&self, i: usize, initial: usize) -> Result<Vec<Cell>, RenderError> {
        let list = self.blockers(i)?;
        let boundary = list.partition_point(|b| b.0 == Coverage::Hidden);
        let mut cell = Cell::whole(self.work)?;
        cell.rank = initial;
        let cells = self.apply(i, &list[..boundary], cell)?;
        let cells = self.assign_ranks(i, &list[boundary..], cells)?;
        self.work.release(list);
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
        let n = &self.nodes[i];
        let batch = self.at[i].batch;
        let before = self.plan.pieces.len();
        let mut cells = self.partition(i, if n.glass { 0 } else { first })?;
        let mut near = usize::MAX;
        let mut far = 0;
        for cell in cells.drain(..) {
            let layer = if n.glass { first + 2 * cell.rank } else { cell.rank };
            near = near.min(layer);
            far = far.max(layer);
            self.emit(i, Level { layer, batch }, Some(&cell))?;
            self.work.release(cell.vertices);
        }
        self.work.release(cells);
        if n.glass {
            self.at[i] = Placement { first: near, last: far, batch, pieces: before..self.plan.pieces.len() };
        }
        Ok(())
    }

    fn glass_passes(&mut self) -> Result<(), RenderError> {
        for group in self.components.ranges() {
            if !self.nodes[group[0]].glass {
                continue;
            }
            let first = group
                .iter()
                .flat_map(|&i| self.nodes[i].nearer.iter())
                .filter(|&&j| self.nodes[j].glass && self.components.start[group[0]] != self.components.start[j])
                .map(|&j| self.at[j].last + 2)
                .max()
                .unwrap_or(1);
            for &i in group {
                self.resolve(i, first)?;
            }
        }
        Ok(())
    }

    // Each nearer sheet gives a lower bound and each farther one an
    // upper bound. Only inconsistent intervals need local glass masks.
    fn intervals(&mut self) -> Result<(), RenderError> {
        let mut targets = self.work.vec("mesh intervals", self.meshes.len())?;
        targets.resize(self.meshes.len(), (0, usize::MAX));
        for (i, a) in self.nodes.iter().enumerate().filter(|(_, n)| n.glass) {
            if self.at[i].pieces.is_empty() {
                continue;
            }
            for &j in &a.nearer {
                if !self.nodes[j].glass {
                    self.at[j].last = self.at[j].last.min(self.at[i].first - 1);
                }
            }
        }
        for (i, a) in self.nodes.iter().enumerate().filter(|(_, n)| !n.glass) {
            let lo = a
                .nearer
                .iter()
                .filter(|&&j| self.nodes[j].glass && !self.at[j].pieces.is_empty())
                .map(|&j| self.at[j].last + 1)
                .max()
                .unwrap_or(0);
            self.at[i].first = lo;
            let (begin, end) = &mut targets[a.mesh];
            *begin = (*begin).max(lo);
            *end = (*end).min(self.at[i].last);
        }
        for (i, n) in self.nodes.iter().enumerate().filter(|(_, n)| !n.glass) {
            let (begin, end) = targets[n.mesh];
            let p = &mut self.at[i];
            let lo = if begin <= end { begin } else { p.first };
            (p.first, p.last) = (p.last.min(lo), lo);
        }
        self.work.release(targets);
        Ok(())
    }

    fn opaque_batch(&self, i: usize) -> usize {
        let a = &self.nodes[i];
        a.nearer
            .iter()
            .copied()
            .filter(|&j| !self.nodes[j].glass && self.components.start[i] != self.components.start[j])
            .map(|j| {
                let b = &self.nodes[j];
                let split = a.mesh != b.mesh || a.front && !b.front;
                self.at[j].batch + usize::from(split)
            })
            .max()
            .unwrap_or(0)
    }

    fn opaque_passes(&mut self) -> Result<(), RenderError> {
        for group in self.components.ranges() {
            if self.nodes[group[0]].glass {
                continue;
            }
            let batch = group.iter().map(|&i| self.opaque_batch(i)).max().unwrap_or(0);
            for &i in group {
                self.at[i].batch = batch;
            }
            for &i in group {
                self.resolve(i, self.at[i].first)?;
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
    let mut at = work.vec("paint intervals", nodes.len())?;
    at.resize(nodes.len(), Placement::new());
    let plan = Schedule {
        pieces: work.vec("paint sequence", nodes.len())?,
        fragments: Vec::new(),
        sheets: sheets(nodes, meshes.len(), work)?,
    };
    let mut solver = Solver { nodes, meshes, components, work, plan, at };
    if let Some(p) = prof {
        for group in components.ranges().filter(|g| g.len() > 1) {
            p.face_scc_count += 1;
            p.max_face_scc_tris = p.max_face_scc_tris.max(group.len());
            p.cycle_faces += group.len();
        }
    }
    solver.glass_passes()?;
    solver.intervals()?;
    solver.opaque_passes()?;
    let mut pieces = std::mem::take(&mut solver.plan.pieces);
    pieces.sort_unstable_by_key(|p| (Reverse(p.level), solver.paint_key(p.source), p.fragment));
    solver.plan.pieces = pieces;
    work.release(solver.at);
    Ok(solver.plan)
}
