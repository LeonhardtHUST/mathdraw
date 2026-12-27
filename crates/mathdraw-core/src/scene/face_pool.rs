//! A single projected face graph, independent of object or material boundaries.
use super::{profile, Face, ProjectedMesh2D, ProjectedTri2D, RenderError, Workspace, WorldTolerance};
use glam::{DVec2, DVec3};

pub(super) struct Node {
    pub mesh: usize,
    pub front: bool,
    pub slot: usize,
    pub glass: bool,
    // A linked cycle represents the scope that receives opacity once.
    pub peer: Option<usize>,
    // Edges point towards the eye. A crossing gives both directions.
    pub nearer: Vec<usize>,
}

impl Node {
    fn bounds(&self, meshes: &[ProjectedMesh2D]) -> (DVec2, DVec2) {
        super::tri_bbox_2d(&self.triangle(meshes).p)
    }

    pub fn face(&self, meshes: &[ProjectedMesh2D]) -> Face {
        let t = self.triangle(meshes);
        Face::new(t.p, t.depth_key)
    }

    pub fn triangle<'a>(&self, meshes: &'a [ProjectedMesh2D]) -> &'a ProjectedTri2D {
        let mesh = &meshes[self.mesh];
        if self.front {
            &mesh.front_tris[self.slot]
        } else {
            &mesh.back_tris[self.slot]
        }
    }
}

#[derive(Clone)]
struct BvhNode {
    lo: DVec2,
    hi: DVec2,
    skip: usize,
    start: usize,
    count: usize,
}

/// Preorder layout. A rejected subtree costs one jump, with no query stack.
pub(crate) struct BvhIndex {
    nodes: Vec<BvhNode>,
    order: Vec<usize>,
}

impl BvhIndex {
    const LEAF_CAP: usize = 8;

    fn capacity(n: usize) -> usize {
        2 * n.div_ceil(Self::LEAF_CAP).next_power_of_two() - 1
    }

    pub(crate) fn build(order: Vec<usize>, bounds: impl Fn(usize) -> (DVec2, DVec2)) -> Self {
        Self::with_nodes(Vec::with_capacity(Self::capacity(order.len())), order, bounds)
    }

    pub(super) fn checked(
        n: usize,
        bounds: impl Fn(usize) -> (DVec2, DVec2),
        work: &Workspace,
    ) -> Result<Self, RenderError> {
        let mut ids = work.vec("spatial index", n)?;
        ids.extend(0..n);
        Ok(Self::with_nodes(work.vec("spatial index", Self::capacity(n))?, ids, bounds))
    }

    pub(super) fn release(self, work: &Workspace) {
        work.release(self.nodes);
        work.release(self.order);
    }

    fn with_nodes(nodes: Vec<BvhNode>, order: Vec<usize>, bounds: impl Fn(usize) -> (DVec2, DVec2)) -> Self {
        let mut tree = Self { nodes, order };
        if !tree.order.is_empty() {
            tree.build_node(&bounds, 0, tree.order.len());
        }
        tree
    }

    fn build_node(&mut self, bounds: &impl Fn(usize) -> (DVec2, DVec2), start: usize, end: usize) {
        let mut lo = DVec2::splat(f64::INFINITY);
        let mut hi = DVec2::splat(f64::NEG_INFINITY);
        for &id in &self.order[start..end] {
            let (a, b) = bounds(id);
            lo = lo.min(a);
            hi = hi.max(b);
        }
        let idx = self.nodes.len();
        let len = end - start;
        let count = if len <= Self::LEAF_CAP { len } else { 0 };
        self.nodes.push(BvhNode { lo, hi, skip: idx + 1, start, count });
        if count > 0 {
            return;
        }
        let axis = usize::from(hi.y - lo.y > hi.x - lo.x);
        let mid = start + len / 2;
        let center = |i| {
            let (a, b) = bounds(i);
            a[axis] + b[axis]
        };
        self.order[start..end]
            .select_nth_unstable_by(mid - start, |&a, &b| center(a).total_cmp(&center(b)).then_with(|| a.cmp(&b)));
        self.build_node(bounds, start, mid);
        self.build_node(bounds, mid, end);
        self.nodes[idx].skip = self.nodes.len();
    }

    pub(crate) fn query(&self, lo: DVec2, hi: DVec2, out: &mut Vec<usize>) {
        out.clear();
        let mut i = 0;
        while let Some(node) = self.nodes.get(i) {
            if lo.cmpgt(node.hi).any() || node.lo.cmpgt(hi).any() {
                i = node.skip;
                continue;
            }
            out.extend_from_slice(&self.order[node.start..node.start + node.count]);
            i += 1;
        }
        out.sort_unstable();
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(super) enum Relation {
    Disjoint,
    Behind,
    Ahead,
    Coplanar,
    Crossing,
}

pub(super) fn classify(a: &Face, b: &Face, poly: &mut Vec<DVec3>) -> Relation {
    let Some(delta) = a.overlap(b, poly) else { return Relation::Disjoint };
    let eps = WorldTolerance::depth_order_eps(a.z.abs().max_element().max(b.z.abs().max_element()));
    let behind = poly.iter().any(|w| w.dot(delta) > eps);
    let ahead = poly.iter().any(|w| w.dot(delta) < -eps);
    match (behind, ahead) {
        (true, true) => Relation::Crossing,
        (true, false) => Relation::Behind,
        (false, true) => Relation::Ahead,
        (false, false) => Relation::Coplanar,
    }
}

fn connect(
    nodes: &mut [Node],
    meshes: &[ProjectedMesh2D],
    i: usize,
    j: usize,
    poly: &mut Vec<DVec3>,
    work: &Workspace,
    prof: &mut Option<profile::VisibilityProfile>,
) -> Result<(), RenderError> {
    let (a, b) = (nodes[i].face(meshes), nodes[j].face(meshes));
    if a.lo.cmpge(b.hi).any() || b.lo.cmpge(a.hi).any() {
        return Ok(());
    }
    let relation = classify(&a, &b, poly);
    if let Some(p) = prof {
        p.unique_exact_pairs += 1;
        p.true_overlap_pairs += usize::from(relation != Relation::Disjoint);
        p.coplanar_pairs += usize::from(relation == Relation::Coplanar);
        p.penetrating_pairs += usize::from(relation == Relation::Crossing);
    }
    // Source order breaks a true depth tie; each pair is visited once, i < j.
    if matches!(relation, Relation::Behind | Relation::Crossing | Relation::Coplanar) {
        work.push("depth dependencies", &mut nodes[i].nearer, j)?;
    }
    if matches!(relation, Relation::Ahead | Relation::Crossing) {
        work.push("depth dependencies", &mut nodes[j].nearer, i)?;
    }
    Ok(())
}

fn link_scope(nodes: &mut [Node], first: usize) {
    let len = nodes.len() - first;
    if len > 1 {
        for (k, n) in nodes[first..].iter_mut().enumerate() {
            n.peer = Some(first + (k + 1) % len);
        }
    }
}

pub(super) fn graph(
    meshes: &[ProjectedMesh2D],
    work: &Workspace,
    prof: &mut Option<profile::VisibilityProfile>,
) -> Result<Vec<Node>, RenderError> {
    let index_time = profile::start_timer(prof);
    let count = meshes.iter().map(|m| m.front_tris.len() + m.back_tris.len()).sum();
    let mut nodes = work.vec("face pool", count)?;
    for (mesh, m) in meshes.iter().enumerate() {
        let glass = m.material.base_color.a < 1.;
        let start = nodes.len();
        for (front, tris) in [(false, &m.back_tris), (true, &m.front_tris)] {
            let first = nodes.len();
            nodes.extend((0..tris.len()).map(|slot| Node { mesh, front, slot, glass, peer: None, nearer: Vec::new() }));
            if glass && m.material.transparency == crate::TransparencyMode::PerSheetGroup {
                link_scope(&mut nodes, first);
            }
        }
        // A fold can cover just a corner of a neighbouring facet. Compute
        // local ranks across the mesh so the uncovered parts stay together.
        if glass && m.material.transparency != crate::TransparencyMode::PerSheetGroup {
            link_scope(&mut nodes, start);
        }
    }
    if count == 0 {
        return Ok(nodes);
    }
    let tree = BvhIndex::checked(count, |i| nodes[i].bounds(meshes), work)?;
    if let Some(p) = prof {
        p.index_us = index_time.unwrap().elapsed().as_micros();
    }
    let graph_time = profile::start_timer(prof);
    let mut ids = work.vec("spatial candidates", count)?;
    // Both the input and output of an overlap step have at most six vertices.
    let mut poly = work.vec("triangle intersection", 2 * 6)?;
    for i in 0..count {
        let (lo, hi) = nodes[i].bounds(meshes);
        tree.query(lo, hi, &mut ids);
        let candidates = &ids[ids.partition_point(|&j| j <= i)..];
        if let Some(p) = prof {
            p.candidate_pairs += candidates.len();
        }
        for &j in candidates {
            connect(&mut nodes, meshes, i, j, &mut poly, work, prof)?;
        }
    }
    work.release(poly);
    work.release(ids);
    tree.release(work);
    if let Some(p) = prof {
        p.graph_us = graph_time.unwrap().elapsed().as_micros();
    }
    Ok(nodes)
}
