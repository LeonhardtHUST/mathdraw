//! Visibility on the common projection of two surfaces.
use super::*;
use crate::tolerance::{parametric, ScreenTolerancePt, WorldTolerance};
use std::collections::{BTreeMap, HashSet};

#[path = "face_batches.rs"]
mod face_batches;
#[path = "face_order.rs"]
mod face_order;
#[path = "face_partition.rs"]
mod face_partition;
#[path = "face_pool.rs"]
mod face_pool;
pub(crate) use face_pool::BvhIndex;
#[path = "face_resolve.rs"]
mod face_resolve;

#[derive(Clone, Copy)]
struct Face {
    p: [DVec2; 3],
    z: DVec3,
    lo: DVec2,
    hi: DVec2,
    area: f64,
}

pub(super) fn depth_key(depths: [f64; 3], perspective: bool) -> DVec3 {
    let z = DVec3::from_array(depths);
    if perspective {
        z.recip()
    } else {
        -z
    }
}

impl Face {
    fn new(p: [DVec2; 3], z: DVec3) -> Self {
        let (lo, hi) = tri_bbox_2d(&p);
        // Larger values are nearer. In perspective, reciprocal depth is affine.
        Self { p, z, lo, hi, area: (p[1] - p[0]).perp_dot(p[2] - p[0]) }
    }
    fn bary(&self, q: DVec2) -> DVec3 {
        let v = q - self.p[0];
        let b = v.perp_dot(self.p[2] - self.p[0]) / self.area;
        let c = (self.p[1] - self.p[0]).perp_dot(v) / self.area;
        DVec3::new(1. - b - c, b, c)
    }
    fn at(&self, w: DVec3) -> DVec2 {
        self.p[0] * w.x + self.p[1] * w.y + self.p[2] * w.z
    }

    fn overlap(&self, b: &Self, polygon: &mut Vec<DVec3>) -> Option<DVec3> {
        if self.area.abs() < ScreenTolerancePt::TRI_DOUBLE_AREA_MIN_PT2
            || b.area.abs() < ScreenTolerancePt::TRI_DOUBLE_AREA_MIN_PT2
            || self.lo.cmpge(b.hi).any()
            || b.lo.cmpge(self.hi).any()
        {
            return None;
        }
        let weights = self.p.map(|q| b.bary(q));
        polygon.clear();
        polygon.extend([DVec3::X, DVec3::Y, DVec3::Z]);
        for k in 0..3 {
            crate::geometry::clip::clip_weights(polygon, DVec3::from_array(weights.map(|w| w[k])));
            if polygon.len() < 3 {
                return None;
            }
        }
        let area = polygon[1..]
            .windows(2)
            .map(|w| (self.at(w[0]) - self.at(polygon[0])).perp_dot(self.at(w[1]) - self.at(polygon[0])))
            .sum::<f64>();
        if area.abs() < ScreenTolerancePt::OVERLAP_AREA_PT2 {
            return None;
        }
        Some(DVec3::from_array(weights.map(|w| w.dot(b.z))) - self.z)
    }
}

pub(crate) struct Index {
    faces: Vec<Face>,
    tree: BvhIndex,
    lo: DVec2,
    hi: DVec2,
}

impl Index {
    fn new(faces: Vec<Face>) -> Self {
        let ids: Vec<_> = (0..faces.len()).collect();
        let tree = BvhIndex::build(ids, |i| (faces[i].lo, faces[i].hi));
        Self::with_tree(faces, tree)
    }

    fn with_tree(faces: Vec<Face>, tree: BvhIndex) -> Self {
        let lo = faces.iter().fold(DVec2::splat(f64::INFINITY), |a, f| a.min(f.lo));
        let hi = faces.iter().fold(-DVec2::splat(f64::INFINITY), |a, f| a.max(f.hi));
        Self { faces, tree, lo, hi }
    }

    fn candidates(&self, f: &Face, ids: &mut Vec<usize>) {
        self.tree.query(f.lo, f.hi, ids);
    }

    pub(crate) fn projected<'a>(tris: impl IntoIterator<Item = &'a ProjectedTri2D>) -> Self {
        Self::new(tris.into_iter().map(|t| Face::new(t.p, DVec3::ZERO)).collect())
    }

    pub(crate) fn overlaps(&self, i: usize, j: usize, scratch: &mut Vec<DVec3>) -> bool {
        self.faces[i].overlap(&self.faces[j], scratch).is_some()
    }

    // Include touching edges and rounding introduced by polygon clipping.
    pub(crate) fn touching(&self, lo: DVec2, hi: DVec2, ids: &mut Vec<usize>) {
        let pad = DVec2::splat(ScreenTolerancePt::CONTOUR_SNAP_PT);
        let (lo, hi) = (lo - pad, hi + pad);
        self.tree.query(lo, hi, ids);
        ids.retain(|&id| !self.faces[id].lo.cmpgt(hi).any() && !lo.cmpgt(self.faces[id].hi).any());
    }
}

pub(crate) type Region = Vec<Vec<[f64; 2]>>;

fn mask(f: &Face, b: &Index) -> Region {
    mask_with_bias(f, b, |_| WorldTolerance::DEPTH_TIE_REL_EPS, false)
}
fn mask_with_bias(f: &Face, b: &Index, bias: impl Fn(usize) -> f64, full_blocker: bool) -> Region {
    let (mut ids, mut poly) = (Vec::new(), Vec::new());
    let mut result = Vec::new();
    b.candidates(f, &mut ids);
    for id in ids {
        let other = &b.faces[id];
        let Some(d) = f.overlap(other, &mut poly) else { continue };
        let eps = f.z.abs().max_element().max(1.) * bias(id);
        if poly.iter().all(|w| w.dot(d) <= eps) {
            continue;
        }
        if full_blocker && poly.iter().all(|w| w.dot(d) > eps) {
            let mut tri = other.p.map(|p| p.to_array());
            if other.area < 0. {
                tri.swap(1, 2);
            }
            result.push(tri.to_vec());
            continue;
        }
        crate::geometry::clip::clip_weights(&mut poly, d);
        if poly.len() < 3 {
            continue;
        }
        if f.area < 0. {
            poly.reverse();
        }
        result.push(poly.iter().map(|&w| f.at(w).to_array()).collect());
    }
    result
}

fn split_layers(layers: Vec<(usize, Region)>, cover: &Region) -> Vec<(usize, Region)> {
    let mut out = Vec::new();
    for (rank, region) in layers {
        let remain = region.overlay(cover, OverlayRule::Difference, FillRule::NonZero);
        out.extend(remain.into_iter().map(|r| (rank, r)));
        let behind = region.overlay(cover, OverlayRule::Intersect, FillRule::NonZero);
        out.extend(behind.into_iter().map(|r| (rank + 1, r)));
    }
    out
}

impl ProjectedEdge2D {
    fn key_at(&self, t: f64) -> f64 {
        let [a, b] = self.depth_key;
        a + t * (b - a)
    }

    fn span(&self, lo: f64, hi: f64, cut: Endpoint) -> Self {
        let mut trace = self.trace.clone();
        let [a, b] = trace.span.arc;
        trace.span.arc = [a + lo * (b - a), a + hi * (b - a)];
        if lo > parametric::T_DEDUP_EPS {
            trace.span.start = cut;
        }
        if hi < 1. - parametric::T_DEDUP_EPS {
            trace.span.end = cut;
        }
        Self {
            trace,
            a: self.a.lerp(self.b, lo),
            b: self.a.lerp(self.b, hi),
            depth_key: [self.key_at(lo), self.key_at(hi)],
            source_face: self.source_face,
        }
    }
}

// A newly cut diagonal is not a mesh edge. Keep only collinear spans
// of a surviving fragment along its source edge.
fn edge_spans(
    fragments: &[&ProjectedTri2D],
    e: &ProjectedEdge2D,
    out: &mut Vec<ProjectedEdge2D>,
    work: &Workspace,
) -> Result<(), RenderError> {
    let eps = ScreenTolerancePt::CONTOUR_SNAP_PT;
    let length = e.a.distance(e.b);
    if length <= eps || fragments.is_empty() {
        return Ok(());
    }
    let dir = (e.b - e.a) / length;
    let mut spans = work.vec("grid edge spans", fragments.len())?;
    for t in fragments {
        let [a, b, c] = t.p.map(|p| p - e.a);
        for (u, v) in [(a, b), (b, c), (c, a)] {
            if dir.perp_dot(u).abs().max(dir.perp_dot(v).abs()) > eps {
                continue;
            }
            let (s, t) = (dir.dot(u), dir.dot(v));
            let span = (s.min(t).max(0.), s.max(t).min(length));
            if span.1 - span.0 > eps {
                work.push("grid edge spans", &mut spans, span)?;
            }
        }
    }
    spans.sort_unstable_by(|a, b| a.0.total_cmp(&b.0));
    let emit = |a, b| e.span(a / length, b / length, Endpoint::Join);
    let mut current = None;
    for &(a, b) in &spans {
        match current {
            Some((s, t)) if a <= t + eps => {
                current = Some((s, b.max(t)));
            }
            prev => {
                if let Some((s, t)) = prev {
                    work.push("visible edges", out, emit(s, t))?;
                }
                current = Some((a, b));
            }
        }
    }
    if let Some((s, t)) = current {
        work.push("visible edges", out, emit(s, t))?;
    }
    work.release(spans);
    Ok(())
}

fn fragment_edges(
    edges: &[ProjectedEdge2D],
    tris: &[ProjectedTri2D],
    work: &Workspace,
) -> Result<Vec<ProjectedEdge2D>, RenderError> {
    if edges.is_empty() || tris.is_empty() {
        return Ok(Vec::new());
    }
    let mut by_face = work.vec("grid edge index", tris.len())?;
    by_face.extend(tris);
    by_face.sort_unstable_by_key(|t| t.source_face);
    let mut out = Vec::new();
    for e in edges {
        let start = by_face.partition_point(|t| t.source_face < e.source_face);
        let end = by_face.partition_point(|t| t.source_face <= e.source_face);
        edge_spans(&by_face[start..end], e, &mut out, work)?;
    }
    work.release(by_face);
    Ok(out)
}

#[derive(Clone, Copy, PartialEq)]
enum Coverage {
    // Keep only the part not covered by a nearer face.
    Visible,
    // Count all nearer faces locally when splitting a transparent surface.
    Layers,
    // Whole transparent facets only need the partial order of their overlaps.
    Order,
}

// Keep only partial blockers in the candidate buffer. Whole coverings
// change the local layer count without adding a boundary to the partition.
fn partial_blockers(
    index: &Index,
    i: usize,
    ranks: &[Option<usize>],
    mode: Coverage,
    candidates: &mut Vec<usize>,
    polygon: &mut Vec<DVec3>,
) -> (usize, usize) {
    let mut rank = 0;
    let mut covered = 0;
    let mut partial = 0;
    let face = &index.faces[i];
    index.candidates(face, candidates);
    for k in 0..candidates.len() {
        let j = candidates[k];
        if j >= i {
            break;
        }
        let Some(other_rank) = ranks[j] else { continue };
        let other = &index.faces[j];
        if face.overlap(other, polygon).is_none() {
            continue;
        }
        rank = rank.max(other_rank + 1);
        if mode == Coverage::Order {
            continue;
        }
        if face.p.iter().all(|&q| other.bary(q).min_element() >= 0.) {
            covered += 1;
            if mode == Coverage::Visible {
                break;
            }
        } else {
            candidates[partial] = j;
            partial += 1;
        }
    }
    candidates.truncate(partial);
    (rank, covered)
}

// A single facet can be the first layer at one point and the third at
// another. Split at the change in coverage, never at an arbitrary batch edge.
pub(super) fn facet_layers(tris: &[ProjectedTri2D], budget: usize) -> Result<Vec<Vec<ProjectedTri2D>>, RenderError> {
    let work = Workspace::new(budget, tris.len());
    let layers = collect_layers(tris, Coverage::Layers, &work)?;
    let mut out = work.vec("facet layers", layers.len())?;
    out.extend(layers.into_iter().map(|layer| layer.tris));
    Ok(out)
}

/// A coverage fragment retains the index of the affine colour field it samples.
/// This is a paint-run index, independent of the mesh's parameter cell ID.
#[derive(Default)]
pub(crate) struct CoverageLayer {
    pub tris: Vec<ProjectedTri2D>,
    pub sources: Vec<usize>,
}

impl CoverageLayer {
    fn push(&mut self, source: usize, tri: ProjectedTri2D, work: &Workspace) -> Result<(), RenderError> {
        if self.tris.len() == self.tris.capacity() {
            // Each emitted triangle needs a matching source index. Leave
            // room for both when the final growth approaches the budget.
            let stride = size_of::<ProjectedTri2D>() + size_of::<usize>();
            let extra = self.tris.len().min(work.remaining() / stride).max(1);
            work.reserve("coverage fragments", &mut self.tris, extra)?;
            work.reserve("coverage sources", &mut self.sources, extra)?;
        }
        self.sources.push(source);
        self.tris.push(tri);
        work.fragments.set(work.fragments.get() + 1);
        Ok(())
    }
}

// Count from the eye. Reuse the face solver's barycentric partition with
// fixed paint order. There is no second depth test on projected ink.
fn visit_coverage(
    points: impl ExactSizeIterator<Item = [DVec2; 3]> + DoubleEndedIterator,
    mode: Coverage,
    work: &Workspace,
    mut emit: impl FnMut(usize, usize, Option<&face_partition::Cell>) -> Result<bool, RenderError>,
) -> Result<Vec<Option<usize>>, RenderError> {
    let opaque = mode == Coverage::Visible;
    let n = points.len();
    let mut faces = work.vec("coverage faces", n)?;
    faces.extend(points.rev().map(|p| Face::new(p, DVec3::ZERO)));
    let tree = BvhIndex::checked(n, |i| (faces[i].lo, faces[i].hi), work)?;
    let index = Index::with_tree(faces, tree);
    let mut ranks = work.vec("coverage ranks", n)?;
    let mut candidates = work.vec("coverage candidates", n)?;
    let mut polygon = work.vec("triangle intersection", 2 * 6)?;
    let mut cells = Vec::new();
    for (i, face) in index.faces.iter().enumerate() {
        let source = n - 1 - i;
        let (rank, covered) = partial_blockers(&index, i, &ranks, mode, &mut candidates, &mut polygon);
        if opaque && covered != 0 {
            ranks.push(None);
            continue;
        }
        if candidates.is_empty() {
            emit(source, covered, None)?;
            ranks.push(Some(rank));
            continue;
        }
        let mut boundaries = face_partition::Ranks::default();
        for &j in &candidates {
            boundaries.include(face, &index.faces[j], false, face_partition::Coverage::Facets, work)?;
        }
        work.push("coverage cells", &mut cells, face_partition::Cell::whole(work)?)?;
        boundaries.assign(face, &mut cells, work)?;
        let mut visible = false;
        for cell in cells.drain(..) {
            if !opaque || cell.rank == 0 {
                visible |= emit(source, covered + cell.rank, Some(&cell))?;
            }
            work.release(cell.vertices);
        }
        ranks.push((!opaque || visible).then_some(rank));
    }
    work.release(cells);
    work.release(polygon);
    work.release(candidates);
    index.tree.release(work);
    work.release(index.faces);
    Ok(ranks)
}

/// Equal ranks have disjoint interiors. Larger ranks paint first. Only
/// opaque paint may discard hidden sources. Coordinates are snapped to the
/// output grid, in points, and supplied in the original back-to-front order.
pub fn paint_ranks(
    points: impl ExactSizeIterator<Item = [DVec2; 3]> + DoubleEndedIterator,
    opaque: bool,
    budget: usize,
) -> Result<Vec<Option<usize>>, RenderError> {
    let work = Workspace::new(budget, points.len());
    let mode = if opaque { Coverage::Visible } else { Coverage::Order };
    let mut ranks = visit_coverage(points, mode, &work, |_, _, _| Ok(true))?;
    ranks.reverse();
    Ok(ranks)
}

pub(crate) fn coverage_layers(
    tris: &[ProjectedTri2D],
    opaque: bool,
    budget: usize,
) -> Result<Vec<CoverageLayer>, RenderError> {
    let mode = if opaque { Coverage::Visible } else { Coverage::Layers };
    collect_layers(tris, mode, &Workspace::new(budget, tris.len()))
}

fn collect_layers(
    tris: &[ProjectedTri2D],
    mode: Coverage,
    work: &Workspace,
) -> Result<Vec<CoverageLayer>, RenderError> {
    let mut layers = Vec::new();
    let ranks = visit_coverage(tris.iter().map(|t| t.p), mode, work, |source, rank, cell| {
        while layers.len() <= rank {
            work.push("coverage layers", &mut layers, CoverageLayer::default())?;
        }
        let dst = &mut layers[rank];
        let src = &tris[source];
        let Some(cell) = cell else {
            dst.push(source, src.clone(), work)?;
            return Ok(true);
        };
        let start = dst.tris.len();
        let face = Face::new(src.p, src.depth_key);
        for tri in cell.triangles(src, &face) {
            // A cut thinner than the contour grid has no distinct sides.
            // A bevel on this sliver would paint over the foreground.
            let [a, b, c] = tri.p;
            let longest = a.distance_squared(b).max(a.distance_squared(c)).max(b.distance_squared(c));
            if (b - a).perp_dot(c - a).abs() > ScreenTolerancePt::CONTOUR_SNAP_PT * longest.sqrt() {
                dst.push(source, tri, work)?;
            }
        }
        Ok(dst.tris.len() != start)
    })?;
    work.release(ranks);
    layers.retain(|layer| !layer.tris.is_empty());
    layers.reverse();
    Ok(layers)
}

pub(super) fn finish(m: &mut ProjectedMesh2D) {
    // A sheet clip confines grid strokes to the translucent fill.
    let mat = &m.material;
    if mat.shading != ShadingMode::Gouraud
        || mat.transparency != crate::TransparencyMode::PerSheetGroup
        || mat.base_color.a >= 1.0
        || mat.mesh_edge.is_none()
    {
        return;
    }
    if !m.back_mesh_edges.is_empty() {
        m.back_clip_contours = crate::clip_contour::outline(&m.back_tris);
    }
    if !m.front_mesh_edges.is_empty() {
        m.front_clip_contours = crate::clip_contour::outline(&m.front_tris);
    }
}

pub(super) fn order(
    meshes: Vec<ProjectedMesh2D>,
    work: &Workspace,
    prof: &mut Option<profile::VisibilityProfile>,
) -> Result<Vec<ProjectedMesh2D>, RenderError> {
    let nodes = face_pool::graph(&meshes, work, prof)?;
    let timer = profile::start_timer(prof);
    let components = face_order::components(&nodes, work)?;
    let plan = face_resolve::schedule(&nodes, &meshes, &components, work, prof)?;
    work.release(components.order);
    work.release(components.start);
    if let Some(p) = prof {
        p.resolve_us = timer.unwrap().elapsed().as_micros();
    }
    let timer = profile::start_timer(prof);
    let out = face_batches::assemble(meshes, nodes, plan, work)?;
    if let Some(p) = prof {
        p.rebuild_us = timer.unwrap().elapsed().as_micros();
    }
    Ok(out)
}

fn source_cell(mesh: &TriMesh3D, id: u32) -> [glam::Vec2; 2] {
    let [a, b, c] = mesh.indices[id as usize].map(|i| mesh.vertices[i].uv.as_vec2());
    [a.min(b).min(c), a.max(b).max(c)]
}

// A matching instance is insufficient: a folded surface can occlude itself.
// Only a nearby supporting cell qualifies for the slightly larger depth tolerance.
fn local_cell(cell: [glam::Vec2; 2], uv: [DVec2; 3], d: &crate::Decal) -> bool {
    let lo = uv[0].min(uv[1]).min(uv[2]);
    let hi = uv[0].max(uv[1]).max(uv[2]);
    for axis in 0..2 {
        let (a, b) = (cell[0][axis] as f64, cell[1][axis] as f64);
        let mut dist = 0.5 * (a + b - lo[axis] - hi[axis]);
        if d.periodic[axis] {
            let span = d.domain[axis].1 - d.domain[axis].0;
            dist -= (dist / span).round() * span;
        }
        if dist.abs() > 0.5 * (b - a + hi[axis] - lo[axis]) + parametric::CELL_OVERLAP_EPS {
            return false;
        }
    }
    true
}

struct Blocker {
    source_mesh: usize,
    marker: bool,
    cells: Vec<[glam::Vec2; 2]>,
    face_surfaces: Vec<Option<crate::surface::SurfaceId>>,
    raw_face_surfaces: Vec<Option<crate::surface::SurfaceId>>,
    face_front: Vec<bool>,
    index: Index,
    before: usize,
    alpha: f32,
}

impl Blocker {
    fn bias_for(
        &self,
        id: usize,
        target_sid: Option<crate::surface::SurfaceId>,
        target_support: Option<crate::surface::SurfaceId>,
        front: Option<bool>,
        uv: [DVec2; 3],
        decal: &crate::Decal,
    ) -> f64 {
        if target_sid.is_some()
            && self.face_surfaces.get(id).copied().flatten() == target_sid
            && local_cell(self.cells[id], uv, decal)
        {
            return WorldTolerance::DECAL_DEPTH_REL_EPS;
        }
        if target_support.is_some()
            && self.raw_face_surfaces.get(id).copied().flatten() == target_support
            && self.face_surfaces.get(id).copied().flatten().is_none()
            && front.is_none_or(|f| self.face_front.get(id).copied() == Some(f))
        {
            return WorldTolerance::DECAL_DEPTH_REL_EPS;
        }
        WorldTolerance::DEPTH_TIE_REL_EPS
    }

    fn covers(&self, p: DVec2, z: f64, ids: &mut Vec<usize>) -> bool {
        let f = Face::new([p; 3], DVec3::splat(z));
        self.index.candidates(&f, ids);
        ids.iter().any(|&i| {
            let face = &self.index.faces[i];
            let w = face.bary(p);
            w.min_element() >= -parametric::BARY_EPS
                && w.dot(face.z) > z + WorldTolerance::DEPTH_OCCLUDE_REL_EPS * z.abs().max(1.)
        })
    }
}

pub(crate) struct Cover {
    blockers: Vec<Blocker>,
    present_surfaces: HashSet<crate::surface::SurfaceId>,
    has_markers: bool,
    perspective: bool,
    pub(crate) end: usize,
}

pub(crate) struct Piece {
    pub before: usize,
    pub transmission: f32,
    pub rings: Region,
}

fn dissolve_mask(mut regions: Region) -> Region {
    if regions.len() < 2 {
        return regions;
    }
    let step = ScreenTolerancePt::CONTOUR_SNAP_PT;
    for p in regions.iter_mut().flatten() {
        *p = p.map(|x| (x / step).round() * step);
    }
    // Adjacent intersections share edges. Dissolve them once before
    // splitting each visible piece by this same mask.
    i_overlay::float::overlay::FloatOverlay::with_subj(&regions)
        .overlay(OverlayRule::Union, FillRule::NonZero)
        .into_iter()
        .flatten()
        .collect()
}

fn combine(a: &Region, b: &Region, op: OverlayRule) -> Region {
    a.overlay(b, op, FillRule::NonZero).into_iter().flatten().collect()
}

impl Cover {
    fn push_mesh_side(&mut self, i: usize, mesh: &ProjectedMesh2D, src_mesh: &TriMesh3D, marker: bool, front: bool) {
        let alpha = mesh.material.base_color.a;
        let whole = mesh.material.transparency == crate::TransparencyMode::WholeObjectGroup && alpha < 1.;
        if alpha <= 0. || (whole && !front) {
            return;
        }
        let tris = if front { &mesh.front_tris } else { &mesh.back_tris };
        let (mut cells, mut face_surfaces, mut raw_face_surfaces, mut face_front) =
            (Vec::new(), Vec::new(), Vec::new(), Vec::new());
        let has_surfaces = !mesh.surface_ids.is_empty();
        let faces: Vec<_> = tris
            .iter()
            .map(|t| (t, t.front_facing))
            .chain(mesh.back_tris.iter().filter(|_| whole).map(|t| (t, false)))
            .inspect(|&(t, is_front)| {
                face_front.push(is_front);
                if has_surfaces {
                    let cell = source_cell(src_mesh, t.source_face);
                    let uv_valid = (cell[1] - cell[0]).length_squared() > parametric::UV_CELL_SPAN_SQ_MIN;
                    let surf = src_mesh
                        .face_sources
                        .as_ref()
                        .and_then(|fs| fs.get(t.source_face as usize))
                        .and_then(|fs| src_mesh.surfaces.get(fs.surface as usize));
                    let raw_sid = surf.map(|s| s.support_id);
                    if !marker {
                        self.present_surfaces.extend(raw_sid);
                    }
                    let sid = surf
                        .filter(|s| {
                            uv_valid && !matches!(s.retained_domain(), crate::surface::RetainedDomain::UnresolvedTrim)
                        })
                        .map(|s| s.id);
                    cells.push(cell);
                    face_surfaces.push(sid);
                    raw_face_surfaces.push(raw_sid);
                }
            })
            .map(|(t, _)| Face::new(t.p, t.depth_key))
            .collect();
        if faces.is_empty() {
            return;
        }
        let before = 2 * i + usize::from(front);
        self.blockers.push(Blocker {
            source_mesh: mesh.source_mesh,
            marker,
            cells,
            face_surfaces,
            raw_face_surfaces,
            face_front,
            index: Index::new(faces),
            before,
            alpha,
        });
    }

    pub(crate) fn new(meshes: &[ProjectedMesh2D], raw: &[&SceneMesh], scene: &Scene3D, needed: bool) -> Self {
        let has_markers = raw.len() > scene.meshes.len();
        let mut cover = Self {
            blockers: vec![],
            present_surfaces: HashSet::new(),
            has_markers,
            perspective: !scene.camera.is_orthographic(),
            end: 2 * meshes.len(),
        };
        if !needed && !has_markers {
            return cover;
        }
        for (i, mesh) in meshes.iter().enumerate() {
            let marker = mesh.source_mesh >= scene.meshes.len();
            if !needed && !marker {
                continue;
            }
            let src_mesh = &raw[mesh.source_mesh].mesh;
            for front in [false, true] {
                cover.push_mesh_side(i, mesh, src_mesh, marker, front);
            }
        }
        cover
    }

    fn host_support_mask(&self, face: &Face, target_sid: crate::surface::SurfaceId, front: bool, lift: f64) -> Region {
        let mut support = Vec::new();
        let (mut ids, mut poly) = (Vec::new(), Vec::new());
        let max_gap = (lift.abs() * 14.0).max(0.28);
        for b in &self.blockers {
            if b.marker {
                continue;
            }
            b.index.candidates(face, &mut ids);
            for &id in &ids {
                if b.raw_face_surfaces.get(id).copied().flatten() != Some(target_sid)
                    || b.face_front.get(id).copied() != Some(front)
                {
                    continue;
                }
                let Some(d) = face.overlap(&b.index.faces[id], &mut poly) else { continue };
                let w_avg = poly.iter().copied().sum::<DVec3>() / poly.len() as f64;
                let z_d = w_avg.dot(face.z);
                let z_h = z_d + w_avg.dot(d);
                let depth_diff = if self.perspective { (1.0 / z_h - 1.0 / z_d).abs() } else { (z_h - z_d).abs() };
                if !depth_diff.is_finite() || depth_diff > max_gap {
                    continue;
                }
                let mut ring: Vec<[f64; 2]> = poly.iter().map(|&w| face.at(w).to_array()).collect();
                if face.area < 0.0 {
                    ring.reverse();
                }
                support.push(ring);
            }
        }
        support
    }

    pub(crate) fn partition<'a>(
        &self,
        tris: impl Iterator<Item = &'a crate::raster_proj::ScreenTriUv>,
        decal: &crate::Decal,
        front: Option<bool>,
        attenuate: bool,
    ) -> Vec<Piece> {
        let mut visible_parts: Region = Vec::new();
        let mut layers = BTreeMap::<usize, (f32, Region)>::new();
        let target_sid = decal.surface_id();
        let target_support = decal.support_id;
        let host_clip =
            front.and_then(|f| target_support.filter(|sid| self.present_surfaces.contains(sid)).map(|sid| (sid, f)));
        for tri in tris {
            let (p, z) = (tri.p, tri.depth);
            let uv = decal.host_uv(tri.uv);
            let Some(t) = ccw_tri_2d(p[0], p[1], p[2]) else { continue };
            let face = Face::new(p, depth_key(z, self.perspective));
            let base: Region = if let Some((sid, is_front)) = host_clip {
                let support = self.host_support_mask(&face, sid, is_front, decal.lift);
                if support.is_empty() {
                    continue;
                }
                [t.as_slice()]
                    .overlay(&support, OverlayRule::Intersect, FillRule::NonZero)
                    .into_iter()
                    .flatten()
                    .collect()
            } else {
                vec![t.to_vec()]
            };
            if base.is_empty() {
                continue;
            }
            let mut tri_opaque = Vec::new();
            for b in &self.blockers {
                let bias = |id| b.bias_for(id, target_sid, target_support, front, uv, decal);
                let covered = mask_with_bias(&face, &b.index, bias, b.alpha >= 1.);
                if covered.is_empty() {
                    continue;
                }
                if b.alpha >= 1. {
                    tri_opaque.extend(covered);
                } else {
                    layers.entry(b.before).or_insert_with(|| (b.alpha, Vec::new())).1.extend(covered);
                }
            }
            if tri_opaque.is_empty() {
                visible_parts.extend(base);
            } else {
                visible_parts.extend(combine(&base, &tri_opaque, OverlayRule::Difference));
            }
        }
        if visible_parts.is_empty() {
            return vec![];
        }
        let visible: Region = if visible_parts.len() == 1 {
            visible_parts
        } else {
            i_overlay::float::overlay::FloatOverlay::with_subj(&visible_parts)
                .overlay(OverlayRule::Union, FillRule::NonZero)
                .into_iter()
                .flatten()
                .collect()
        };
        if visible.is_empty() {
            return vec![];
        }
        let mut parts = vec![Piece { before: self.end, transmission: 1., rings: visible }];
        for (before, (alpha, mask)) in layers {
            let mask = dissolve_mask(mask);
            let mut next = Vec::new();
            for mut part in parts {
                if !attenuate && part.before < before {
                    next.push(part);
                    continue;
                }
                let behind = combine(&part.rings, &mask, OverlayRule::Intersect);
                if !behind.is_empty() {
                    part.rings = combine(&part.rings, &mask, OverlayRule::Difference);
                    next.push(Piece {
                        before: before.min(part.before),
                        transmission: part.transmission * (1. - alpha),
                        rings: behind,
                    });
                }
                if !part.rings.is_empty() {
                    next.push(part);
                }
            }
            parts = next;
        }
        parts
    }

    // Curve bias compensates for chord error on sampled hosts. It can exceed
    // the entire thickness of a small arrowhead, which has no such error.
    pub(super) fn behind_marker(&self, p: DVec3, ctx: &crate::VisibilityContext) -> bool {
        if !self.has_markers {
            return false;
        }
        let Some((q, depth)) = ctx.camera.project_point(p, ctx.viewport_pt) else { return false };
        let z = if self.perspective { depth.recip() } else { -depth };
        let mut ids = Vec::new();
        self.blockers.iter().rev().find(|b| b.alpha >= 1. && b.covers(q, z, &mut ids)).is_some_and(|b| b.marker)
    }

    pub(crate) fn at(&self, p: DVec2, depth: f64, visible_support: Option<usize>) -> (usize, f32) {
        let mut slot = self.end;
        let mut transmission = 1.;
        let z = if self.perspective { depth.recip() } else { -depth };
        let mut ids = Vec::new();
        for b in &self.blockers {
            if Some(b.source_mesh) != visible_support && b.covers(p, z, &mut ids) {
                slot = slot.min(b.before);
                transmission *= 1. - b.alpha;
            }
        }
        (slot, transmission)
    }
}

/// Local depth ordering of transparent decal groups. Coplanar ties retain input order.
pub(super) struct DecalIndex(Index);

impl DecalIndex {
    pub(super) fn build(tris: impl Iterator<Item = WrappedTriDepth>, cam: &CameraSpec) -> Self {
        let faces = tris.map(|(p, z)| Face::new(p, depth_key(z, !cam.is_orthographic()))).collect();
        Self(Index::new(faces))
    }

    pub(super) fn nearer(&self, other: &Self) -> Region {
        let (a, b) = (&self.0, &other.0);
        if a.lo.cmpge(b.hi).any() || b.lo.cmpge(a.hi).any() {
            return vec![];
        }
        let mut regions = Vec::new();
        for f in &a.faces {
            regions.extend(mask(f, b));
        }
        dissolve_mask(regions)
    }
}

pub(super) fn rank(rings: Region, masks: &[Region]) -> BTreeMap<std::cmp::Reverse<usize>, Region> {
    let mut parts = vec![(0, rings)];
    for mask in masks {
        parts = split_layers(parts, mask);
    }
    let mut result = BTreeMap::<_, Region>::new();
    for (i, r) in parts {
        result.entry(std::cmp::Reverse(i)).or_default().extend(r);
    }
    result
}

#[cfg(test)]
mod self_intersection_tests {
    use super::*;

    fn mk_tri(p: [DVec2; 3], depths: [f64; 3], front_facing: bool, color: ColorRgba) -> ProjectedTri2D {
        let dk = depth_key(depths, false);
        let depth = (depths[0] + depths[1] + depths[2]) / 3.0;
        ProjectedTri2D { source_face: 0, p, depth, depth_key: dk, color, vertex_colors: [color; 3], front_facing }
    }

    #[test]
    fn partial_coverage_charges_the_live_partition_and_emitted_fragments() {
        let red = ColorRgba::rgb(1., 0., 0.);
        let small = |i: usize| {
            let a = DVec2::new(1. + 2. * (i % 10) as f64, 1. + 2. * (i / 10) as f64);
            mk_tri([a, a + DVec2::X, a + DVec2::Y], [1.; 3], true, red)
        };
        let mut tris: Vec<_> = (0..81).map(small).collect();
        let index_budget = 16 * 1024;
        let mesh_budget = 40 * 1024;
        let ranks = |ts: &[ProjectedTri2D]| paint_ranks(ts.iter().map(|t| t.p), true, index_budget);
        assert_eq!(ranks(&tris).unwrap().len(), 81);
        assert_eq!(visible_sheet(&tris, mesh_budget).unwrap().len(), 81);
        // One background face with eighty disjoint interior holes. The
        // index is unchanged in size, only the local partition grows.
        tris[0] = mk_tri([DVec2::ZERO, DVec2::Y * 40., DVec2::X * 40.], [2.; 3], false, red);
        assert!(matches!(ranks(&tris), Err(RenderError::VisibilityBudgetExceeded { active_faces: 81, .. })));
        for opaque in [true, false] {
            assert!(matches!(
                coverage_layers(&tris, opaque, mesh_budget),
                Err(RenderError::VisibilityBudgetExceeded { active_faces: 81, .. })
            ));
            let work = Workspace::new(1024 * 1024, tris.len());
            let mode = if opaque { Coverage::Visible } else { Coverage::Layers };
            let mut layers = collect_layers(&tris, mode, &work).unwrap();
            assert_eq!(layers.len(), if opaque { 1 } else { 2 });
            let area: f64 =
                layers.iter().flat_map(|l| &l.tris).map(|t| Face::new(t.p, t.depth_key).area.abs() * 0.5).sum();
            let expected = if opaque { 800. } else { 840. };
            assert!((area - expected).abs() < ScreenTolerancePt::CONTOUR_SNAP_PT, "{area}");
            for layer in &layers {
                assert_eq!(layer.tris.len(), layer.sources.len());
                for (tri, &source) in layer.tris.iter().zip(&layer.sources) {
                    assert!((tri.depth - tris[source].depth).abs() < ScreenTolerancePt::CONTOUR_SNAP_PT);
                }
            }
            for layer in layers.drain(..) {
                work.release(layer.tris);
                work.release(layer.sources);
            }
            work.release(layers);
            assert_eq!(work.remaining(), 1024 * 1024);
        }
    }

    #[test]
    fn partial_coverage_does_not_promote_a_collapsed_cut_to_a_painted_rim() {
        let face = |size: f64| {
            mk_tri([DVec2::ZERO, DVec2::X * size, DVec2::Y * size], [1.; 3], true, ColorRgba::rgb(1., 0., 0.))
        };
        let counts = |gap| {
            let layers = coverage_layers(&[face(10.), face(10. - gap)], true, usize::MAX).unwrap();
            layers[0].sources.iter().filter(|&&id| id == 0).count()
        };
        assert_eq!(counts(ScreenTolerancePt::CONTOUR_SNAP_PT / 2.), 0);
        assert!(counts(4. * ScreenTolerancePt::CONTOUR_SNAP_PT) > 0);
    }

    #[test]
    fn hidden_fold_does_not_split_the_front_gradient() {
        let red = ColorRgba::new(1., 0., 0., 0.5);
        let blue = ColorRgba::new(0., 0., 1., 0.5);
        let hidden = mk_tri([DVec2::ZERO, DVec2::X, DVec2::Y], [2.; 3], false, blue);
        let mut front = mk_tri([DVec2::ZERO, DVec2::X * 3., DVec2::Y * 3.], [1.; 3], true, red);
        front.vertex_colors[1] = blue;
        let layers = facet_layers(&[hidden.clone(), hidden, front.clone()], usize::MAX).unwrap();
        assert_eq!(layers.len(), 3);
        assert_eq!(layers[2].len(), 1);
        assert_eq!(layers[2][0].p, front.p);
        assert_eq!(layers[2][0].vertex_colors.map(|c| c.b), [0., 1., 0.]);
    }

    #[test]
    fn facet_layers_follow_local_coverage_and_paint_order() {
        let square = |x, color| {
            let a = DVec2::new(x, 0.);
            let b = a + DVec2::X * 10.;
            let c = a + DVec2::splat(10.);
            let d = a + DVec2::Y * 10.;
            [[a, b, c], [a, d, c]].map(|p| mk_tri(p, [1.; 3], true, color))
        };
        let red = ColorRgba::new(1., 0., 0., 0.5);
        let blue = ColorRgba::new(0., 0., 1., 0.5);
        let first = square(0., red);
        assert_eq!(facet_layers(&first, usize::MAX).unwrap().len(), 1);
        let layers = facet_layers(&[first.clone(), square(5., blue), first].concat(), usize::MAX).unwrap();
        assert_eq!(layers.len(), 3);
        let area = |ts: &[ProjectedTri2D]| ts.iter().map(|t| Face::new(t.p, t.depth_key).area.abs() * 0.5).sum::<f64>();
        for (ts, expected) in layers.iter().zip([50., 100., 150.]) {
            assert!((area(ts) - expected).abs() < ScreenTolerancePt::CONTOUR_SNAP_PT);
        }
        let sample = |x| {
            layers
                .iter()
                .flatten()
                .filter(|t| Face::new(t.p, t.depth_key).bary(DVec2::new(x, 3.75)).min_element() > 0.)
                .map(|t| t.color.r)
                .collect::<Vec<_>>()
        };
        assert_eq!(sample(2.), [1., 1.]);
        assert_eq!(sample(7.), [1., 0., 1.]);
        assert_eq!(sample(12.), [0.]);
    }

    fn sheet(
        work: &Workspace,
        source_mesh: usize,
        mode: crate::TransparencyMode,
        tris: &[ProjectedTri2D],
    ) -> ProjectedMesh2D {
        let side = |front| {
            let mut buf = work.vec("test", tris.len()).unwrap();
            buf.extend(tris.iter().filter(|t| t.front_facing == front).cloned());
            buf
        };
        ProjectedMesh2D {
            material: MaterialSpec {
                base_color: tris[0].color,
                back_color: None,
                specular: 0.2,
                shininess: 16.0,
                crease_angle_deg: 32.0,
                mesh_edge: None,
                transparency: mode,
                shading: ShadingMode::Gouraud,
                cel_bands: None,
            },
            back_tris: side(false),
            front_tris: side(true),
            back_mesh_edges: Vec::new(),
            front_mesh_edges: Vec::new(),
            back_clip_contours: Vec::new(),
            front_clip_contours: Vec::new(),
            avg_depth: 7.0,
            surface_ids: Default::default(),
            source_mesh,
        }
    }

    fn paint(tris: &[ProjectedTri2D]) -> Vec<ProjectedTri2D> {
        let work = Workspace::new(usize::MAX, tris.len());
        let mut meshes = work.vec("test", 1).unwrap();
        meshes.push(sheet(&work, 0, crate::TransparencyMode::PerFacet, tris));
        order(meshes, &work, &mut None)
            .unwrap()
            .into_iter()
            .flat_map(|m| {
                assert!(m.back_tris.is_empty());
                m.front_tris
            })
            .collect()
    }

    #[test]
    fn split_penetrating_tris_eliminates_3d_intersections() {
        let blue = ColorRgba::new(0.1, 0.5, 0.9, 0.55);
        let coral = ColorRgba::new(0.9, 0.4, 0.1, 0.55);
        // Two overlapping triangles that cross in depth along x = 50:
        // Tri A slopes from z = 2 (left) to z = 8 (right); Tri B is flat at z = 5.
        let tri_a = mk_tri(
            [DVec2::new(0.0, 0.0), DVec2::new(100.0, 0.0), DVec2::new(50.0, 100.0)],
            [2.0, 8.0, 5.0],
            true,
            blue,
        );
        let tri_b = mk_tri(
            [DVec2::new(0.0, 100.0), DVec2::new(100.0, 100.0), DVec2::new(50.0, 0.0)],
            [5.0, 5.0, 5.0],
            false,
            coral,
        );

        let tris = paint(&[tri_a, tri_b]);
        // Both colours retain their original area. On every nonempty
        // overlap the later fragment must be at least as close.
        for colour in [coral, blue] {
            let area: f64 =
                tris.iter().filter(|t| t.color.r == colour.r).map(|t| Face::new(t.p, t.depth_key).area.abs()).sum();
            assert!((area - 10000.).abs() < 1e-7);
        }
        let faces: Vec<_> = tris.iter().map(|t| Face::new(t.p, t.depth_key)).collect();
        for (i, a) in faces.iter().enumerate() {
            for b in &faces[i + 1..] {
                use face_pool::Relation::*;
                assert!(matches!(face_pool::classify(a, b, &mut Vec::new()), Behind | Disjoint | Coplanar));
            }
        }
    }

    #[test]
    fn schedule_mixes_front_and_back_for_translucent_per_facet() {
        let blue = ColorRgba::new(0.1, 0.5, 0.9, 0.55);
        let coral = ColorRgba::new(0.9, 0.4, 0.1, 0.55);
        let far_front = mk_tri(
            [DVec2::new(0.0, 0.0), DVec2::new(60.0, 0.0), DVec2::new(30.0, 60.0)],
            [10.0, 10.0, 10.0],
            true,
            blue,
        );
        let near_back = mk_tri(
            [DVec2::new(0.0, 0.0), DVec2::new(60.0, 0.0), DVec2::new(30.0, 60.0)],
            [4.0, 4.0, 4.0],
            false,
            coral,
        );

        let triangles = paint(&[far_front, near_back]);
        assert_eq!(triangles.len(), 2);
        assert!(triangles[0].front_facing);
        assert!(!triangles[1].front_facing);
    }

    #[test]
    fn a_partial_translucent_fold_keeps_the_uncovered_neighbours_in_one_layer() {
        // A small flap covers only the lower right corner of a smooth quad.
        // A global depth per triangle would split the rest of the diagonal
        // into separately antialiased alpha groups.
        let work = Workspace::new(usize::MAX, 3);
        let p = DVec2::new;
        let [a, b, c, d] = [p(0., 0.), p(10., 0.), p(10., 10.), p(0., 10.)];
        let blue = ColorRgba::new(0., 0., 1., 0.5);
        let red = ColorRgba::new(1., 0., 0., 0.5);
        let tris = [
            mk_tri([a, b, c], [5.; 3], true, blue),
            mk_tri([a, c, d], [5.; 3], true, blue),
            mk_tri([b, p(10., 3.), p(7., 0.)], [2.; 3], false, red),
        ];
        let mut meshes = work.vec("test", 1).unwrap();
        meshes.push(sheet(&work, 0, crate::TransparencyMode::PerFacet, &tris));
        let layers = order(meshes, &work, &mut None).unwrap();
        let area = |m: &ProjectedMesh2D| {
            m.front_tris.iter().map(|t| Face::new(t.p, t.depth_key).area.abs() * 0.5).sum::<f64>()
        };
        assert_eq!(layers.len(), 2);
        assert!((area(&layers[0]) - 4.5).abs() < ScreenTolerancePt::OVERLAP_AREA_PT2);
        assert!((area(&layers[1]) - 100.).abs() < ScreenTolerancePt::OVERLAP_AREA_PT2);
    }

    #[test]
    fn near_flank_stays_with_the_front_center_across_an_intervening_sheet() {
        // Two disjoint portions of one sheet lie on opposite sides of a
        // second sheet. A third, unobstructed flank belongs with the near side.
        use crate::TransparencyMode::PerSheetGroup;
        let work = Workspace::new(usize::MAX, 4);
        let triangle = |id, x, z, size, alpha| {
            let o = DVec2::new(x, 0.);
            let mut t = mk_tri(
                [o, o + size * DVec2::X, o + size * DVec2::Y],
                [z; 3],
                true,
                ColorRgba::new(0.3, 0.6, 0.5, alpha),
            );
            t.source_face = id;
            t
        };
        let torus = [triangle(0, 0., 5., 1., 0.96), triangle(1, 4., 2., 1., 0.96), triangle(2, 2., 2., 1., 0.96)];
        let cone = [triangle(0, 0., 3., 3., 0.65)];
        let mut meshes = work.vec("test", 2).unwrap();
        meshes.push(sheet(&work, 0, PerSheetGroup, &torus));
        meshes.push(sheet(&work, 1, PerSheetGroup, &cone));
        let out = order(meshes, &work, &mut None).unwrap();
        let batches: Vec<Vec<_>> = out
            .iter()
            .filter(|m| m.source_mesh == 0)
            .map(|m| {
                let mut ids: Vec<_> = m.front_tris.iter().map(|t| t.source_face).collect();
                ids.sort_unstable();
                ids
            })
            .collect();
        assert_eq!(batches, [vec![0], vec![1, 2]]);
    }

    #[test]
    fn bvh_matches_bruteforce_exactly() {
        let mut seed = 0x1234_5678_9abc_def0_u64;
        let mut next = || {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
            ((seed >> 33) as f64) / ((1u64 << 31) as f64)
        };
        let mut tris = Vec::new();
        for _ in 0..80 {
            let cx = next() * 100.0 - 50.0;
            let cy = next() * 100.0 - 50.0;
            let p = [
                DVec2::new(cx, cy),
                DVec2::new(cx + 1.0 + next() * 18.0, cy + next() * 6.0),
                DVec2::new(cx + next() * 8.0, cy + 1.0 + next() * 18.0),
            ];
            let z = [next() * 10.0 - 5.0, next() * 10.0 - 5.0, next() * 10.0 - 5.0];
            tris.push(mk_tri(p, z, true, ColorRgba::rgb(0., 0., 0.)));
        }

        use face_pool::Relation::*;
        let work = Workspace::new(usize::MAX, tris.len());
        let mesh = sheet(&work, 0, crate::TransparencyMode::PerFacet, &tris);
        let meshes = [mesh];
        let nodes = face_pool::graph(&meshes, &work, &mut None).unwrap();
        for (i, n) in nodes.iter().enumerate() {
            let expected: Vec<_> = (0..nodes.len())
                .filter(|&j| {
                    let rel = face_pool::classify(&n.face(&meshes), &nodes[j].face(&meshes), &mut Vec::new());
                    matches!(rel, Behind | Crossing) || (rel == Coplanar && i < j)
                })
                .collect();
            assert_eq!(n.nearer, expected, "face {i}");
        }
    }

    #[test]
    fn deep_visibility_cycle_uses_a_heap_stack() {
        let total = 50_000;
        let nodes: Vec<_> = (0..total)
            .map(|i| face_pool::Node {
                mesh: 0,
                front: true,
                slot: i,
                glass: false,
                peer: None,
                nearer: vec![(i + 1) % total],
            })
            .collect();
        let groups = face_order::components(&nodes, &Workspace::new(usize::MAX, total)).unwrap();
        assert_eq!(groups.ranges().map(<[_]>::len).collect::<Vec<_>>(), [total]);
    }

    #[test]
    fn coverage_difference_is_independent_of_subject_and_occluder_winding() {
        let a = [DVec2::ZERO, 10. * DVec2::X, 10. * DVec2::Y];
        let b = [DVec2::ZERO, 4. * DVec2::X, 4. * DVec2::Y];
        let shape = |p, front| mk_tri(p, [1.; 3], front, ColorRgba::rgb(1., 0., 0.));
        for outer in [a, [a[0], a[2], a[1]]] {
            for inner in [b, [b[0], b[2], b[1]]] {
                let faces = [shape(outer, false), shape(inner, true)];
                let layers = coverage_layers(&faces, true, usize::MAX).unwrap();
                let area: f64 = layers[0]
                    .tris
                    .iter()
                    .filter(|t| !t.front_facing)
                    .map(|t| Face::new(t.p, t.depth_key).area.abs() * 0.5)
                    .sum();
                assert!((area - 42.).abs() < 1e-6);
            }
        }
    }
}
