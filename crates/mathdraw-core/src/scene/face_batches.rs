//! Pack an already ordered sequence without moving ink past a paint barrier.
use super::face_pool::{BvhIndex, Node};
use super::face_resolve::{Piece, Schedule};
use super::{fragment_edges, Face, ProjectedEdge2D, ProjectedMesh2D, ProjectedTri2D, RenderError, Workspace};
use crate::tolerance::{parametric, ScreenTolerancePt, WorldTolerance};
use crate::TransparencyMode;

fn empty_batch(tmpl: &ProjectedMesh2D) -> ProjectedMesh2D {
    ProjectedMesh2D {
        surface_ids: tmpl.surface_ids.clone(),
        source_mesh: tmpl.source_mesh,
        material: tmpl.material.clone(),
        front_tris: Vec::new(),
        back_tris: Vec::new(),
        front_clip_contours: Vec::new(),
        back_clip_contours: Vec::new(),
        front_mesh_edges: Vec::new(),
        back_mesh_edges: Vec::new(),
        avg_depth: tmpl.avg_depth,
    }
}

fn make_batch(
    meshes: &[ProjectedMesh2D],
    nodes: &[Node],
    fragments: &[ProjectedTri2D],
    pieces: &[Piece],
    work: &Workspace,
) -> Result<ProjectedMesh2D, RenderError> {
    let tmpl = &meshes[nodes[pieces[0].source].mesh];
    let mut batch = empty_batch(tmpl);
    let mixed = tmpl.material.base_color.a < 1. && tmpl.material.transparency == TransparencyMode::PerFacet;
    let front_count = pieces.iter().filter(|p| mixed || nodes[p.source].front).count();
    batch.front_tris = work.vec("ordered triangles", front_count)?;
    batch.back_tris = work.vec("ordered triangles", pieces.len() - front_count)?;
    let mut depth = 0.;
    for p in pieces {
        let n = &nodes[p.source];
        let t = p.fragment.map_or_else(|| n.triangle(meshes), |k| &fragments[k]);
        depth += t.depth;
        let dst = if mixed || n.front { &mut batch.front_tris } else { &mut batch.back_tris };
        dst.push(t.clone());
    }
    batch.avg_depth = depth / pieces.len() as f64;
    batch.front_mesh_edges = fragment_edges(&tmpl.front_mesh_edges, &batch.front_tris, work)?;
    batch.back_mesh_edges = fragment_edges(&tmpl.back_mesh_edges, &batch.back_tris, work)?;
    if mixed {
        let extra = fragment_edges(&tmpl.back_mesh_edges, &batch.front_tris, work)?;
        work.append("visible edges", &mut batch.front_mesh_edges, extra)?;
    }
    Ok(batch)
}

pub(super) fn assemble(
    meshes: Vec<ProjectedMesh2D>,
    nodes: Vec<Node>,
    plan: Schedule,
    work: &Workspace,
) -> Result<Vec<ProjectedMesh2D>, RenderError> {
    let key = |p: &Piece| (p.level, nodes[p.source].mesh);
    let mut out = work.vec("paint batches", meshes.len())?;
    for pieces in plan.pieces.chunk_by(|a, b| key(a) == key(b)) {
        let batch = make_batch(&meshes, &nodes, &plan.fragments, pieces, work)?;
        work.push("paint batches", &mut out, batch)?;
    }
    let mut meshes = meshes;
    // Only scheduled pieces own fill and grid ink. No surviving
    // fragments means there is no paint batch for this mesh.
    for tmpl in meshes.drain(..) {
        work.release(tmpl.front_tris);
        work.release(tmpl.back_tris);
        work.release(tmpl.front_mesh_edges);
        work.release(tmpl.back_mesh_edges);
    }
    work.release(meshes);
    work.release(plan.pieces);
    work.release(plan.fragments);
    let mut nodes = nodes;
    for n in nodes.drain(..) {
        work.release(n.nearer);
    }
    work.release(nodes);
    if out.iter().any(|m| !m.front_mesh_edges.is_empty() || !m.back_mesh_edges.is_empty()) {
        clip_occluded_mesh_edges(&mut out, work)?;
        if out.len() > 1 {
            out = defer_opaque_run_edges(out, work)?;
        }
    }
    Ok(out)
}

// Opaque faces in the same batch can fold over each other. Compare depth
// only on the part of the segment actually inside the projected triangle.
fn covered_span(e: &ProjectedEdge2D, face: &Face) -> Option<(f64, f64)> {
    if face.area.abs() < ScreenTolerancePt::TRI_DOUBLE_AREA_MIN_PT2 {
        return None;
    }
    let bounds = glam::DVec3::AXES.map(|axis| axis.extend(0.).to_array());
    let (lo, hi) = crate::geometry::clip::interval(face.bary(e.a), face.bary(e.b), &bounds)?;
    let delta = |t| face.bary(e.a.lerp(e.b, t)).dot(face.z) - e.key_at(t);
    let (a, b) = (delta(lo), delta(hi));
    let eps = WorldTolerance::depth_order_eps(face.z.abs().max_element());
    // A shared edge or a coplanar support does not obscure its own line.
    if a.max(b) <= eps {
        return None;
    }
    if a.min(b) >= -eps {
        return Some((lo, hi));
    }
    let cross = lo + (hi - lo) * (a / (a - b));
    Some(if a > 0. { (lo, cross) } else { (cross, hi) })
}

/// Gather the covered intervals once and sweep their union in segment order.
struct EdgeSweep<'a> {
    faces: Vec<Face>,
    index: BvhIndex,
    candidates: Vec<usize>,
    cuts: Vec<(f64, f64)>,
    work: &'a Workspace,
}

impl EdgeSweep<'_> {
    fn clip(&mut self, edges: &mut Vec<ProjectedEdge2D>) -> Result<(), RenderError> {
        if edges.is_empty() || self.faces.is_empty() {
            return Ok(());
        }
        let snap = glam::DVec2::splat(ScreenTolerancePt::CONTOUR_SNAP_PT);
        let mut out = self.work.vec("clipped edges", edges.len())?;
        for e in edges.iter() {
            self.index.query(e.a.min(e.b) - snap, e.a.max(e.b) + snap, &mut self.candidates);
            self.cuts.clear();
            for cut in self.candidates.iter().filter_map(|&i| covered_span(e, &self.faces[i])) {
                self.work.push("edge intersections", &mut self.cuts, cut)?;
            }
            self.cuts.sort_unstable_by(|a, b| a.0.total_cmp(&b.0));
            let mut start = 0_f64;
            for (end, next) in self.cuts.iter().copied().chain([(1., 1.)]) {
                if end - start > parametric::T_DEDUP_EPS {
                    let edge = e.span(start, end, super::Endpoint::Occluded);
                    self.work.push("clipped edges", &mut out, edge)?;
                }
                start = start.max(next);
            }
        }
        self.work.release(std::mem::replace(edges, out));
        Ok(())
    }
}

fn clip_occluded_mesh_edges(out: &mut [ProjectedMesh2D], work: &Workspace) -> Result<(), RenderError> {
    let opaque = out.iter().filter(|m| m.material.base_color.a >= 1.);
    let count = opaque.clone().map(|m| m.front_tris.len() + m.back_tris.len()).sum();
    let mut faces = work.vec("edge occluders", count)?;
    for m in opaque {
        faces.extend(m.front_tris.iter().chain(&m.back_tris).map(|t| Face::new(t.p, t.depth_key)));
    }
    let index = BvhIndex::checked(count, |i| (faces[i].lo, faces[i].hi), work)?;
    let candidates = work.vec("edge candidates", count)?;
    let mut sweep = EdgeSweep { faces, index, candidates, cuts: Vec::new(), work };
    for cur in out {
        sweep.clip(&mut cur.front_mesh_edges)?;
        sweep.clip(&mut cur.back_mesh_edges)?;
    }
    sweep.index.release(work);
    work.release(sweep.faces);
    work.release(sweep.candidates);
    work.release(sweep.cuts);
    Ok(())
}

fn collect_edges(
    groups: &mut Vec<ProjectedMesh2D>,
    batch: &mut ProjectedMesh2D,
    work: &Workspace,
) -> Result<(), RenderError> {
    if batch.front_mesh_edges.is_empty() && batch.back_mesh_edges.is_empty() {
        return Ok(());
    }
    let mut group = empty_batch(batch);
    group.front_mesh_edges = std::mem::take(&mut batch.front_mesh_edges);
    group.back_mesh_edges = std::mem::take(&mut batch.back_mesh_edges);
    if let Some(g) = groups.iter_mut().find(|g| g.source_mesh == batch.source_mesh) {
        work.append("edge overlays", &mut g.front_mesh_edges, group.front_mesh_edges)?;
        work.append("edge overlays", &mut g.back_mesh_edges, group.back_mesh_edges)?;
        return Ok(());
    }
    work.push("edge overlays", groups, group)
}

/// Keep visible strokes above their opaque run and below the next glass surface.
fn defer_opaque_run_edges(
    mut out: Vec<ProjectedMesh2D>,
    work: &Workspace,
) -> Result<Vec<ProjectedMesh2D>, RenderError> {
    let mut res = work.vec("paint batches", out.len())?;
    let mut deferred = Vec::new();
    for mut batch in out.drain(..) {
        if batch.material.base_color.a < 1.0 {
            work.reserve("paint batches", &mut res, deferred.len())?;
            res.append(&mut deferred);
        } else {
            collect_edges(&mut deferred, &mut batch, work)?;
        }
        work.push("paint batches", &mut res, batch)?;
    }
    work.release(out);
    work.append("paint batches", &mut res, deferred)?;
    Ok(res)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ColorRgba;
    use glam::{DVec2, DVec3};
    #[test]
    fn shared_mesh_edge_survives_same_mesh_batch_split() {
        // Two adjacent front triangles of the same mesh (source_mesh = 0) share edge (0,0)-(100,0).
        // Because Faceted mode deduplicates grid edges to a single source_face (0), splitting the
        // two triangles into separate batches must NOT let the later neighbor clip their shared edge.
        let mat = crate::MaterialSpec {
            base_color: ColorRgba::rgb(0.6, 0.6, 0.6),
            back_color: None,
            specular: 0.0,
            shininess: 16.0,
            crease_angle_deg: 25.0,
            cel_bands: None,
            mesh_edge: Some(crate::MeshEdge::ParameterGrid(crate::StrokeStyle::solid(
                ColorRgba::rgb(0.0, 0.0, 0.0),
                0.5,
            ))),
            transparency: crate::TransparencyMode::PerSheetGroup,
            shading: crate::ShadingMode::Faceted,
        };
        let t0 = ProjectedTri2D {
            p: [DVec2::new(0.0, 0.0), DVec2::new(100.0, 0.0), DVec2::new(50.0, 60.0)],
            color: ColorRgba::rgb(0.6, 0.6, 0.6),
            vertex_colors: [ColorRgba::rgb(0.6, 0.6, 0.6); 3],
            depth: 5.0,
            depth_key: DVec3::splat(-5.0),
            source_face: 0,
            front_facing: true,
        };
        let t1 = ProjectedTri2D {
            p: [DVec2::new(0.0, 0.0), DVec2::new(50.0, -60.0), DVec2::new(100.0, 0.0)],
            color: ColorRgba::rgb(0.6, 0.6, 0.6),
            vertex_colors: [ColorRgba::rgb(0.6, 0.6, 0.6); 3],
            depth: 5.0,
            depth_key: DVec3::splat(-5.0),
            source_face: 1,
            front_facing: true,
        };
        let shared_edge = super::super::ProjectedEdge2D {
            trace: Default::default(),
            source_face: 0,
            a: DVec2::new(0.0, 0.0),
            b: DVec2::new(100.0, 0.0),
            depth_key: [-5.; 2],
        };
        let make_batch = |tri: ProjectedTri2D, edges: Vec<super::super::ProjectedEdge2D>| ProjectedMesh2D {
            surface_ids: Default::default(),
            source_mesh: 0,
            material: mat.clone(),
            front_tris: vec![tri],
            back_tris: Vec::new(),
            front_clip_contours: Vec::new(),
            back_clip_contours: Vec::new(),
            front_mesh_edges: edges,
            back_mesh_edges: Vec::new(),
            avg_depth: 5.0,
        };
        // Also place a small occluder from another mesh (source_mesh = 1) strictly covering [40, 60].
        let occluder_tri = ProjectedTri2D {
            p: [DVec2::new(40.0, -10.0), DVec2::new(60.0, -10.0), DVec2::new(50.0, 10.0)],
            color: ColorRgba::rgb(0.05, 0.05, 0.05),
            vertex_colors: [ColorRgba::rgb(0.05, 0.05, 0.05); 3],
            depth: 4.0,
            depth_key: DVec3::splat(-4.0),
            source_face: 0,
            front_facing: true,
        };
        let mut occluder = make_batch(occluder_tri, Vec::new());
        occluder.source_mesh = 1;
        occluder.material.mesh_edge = None;

        let work = Workspace::new(usize::MAX, 3);
        let mut out = work.vec("test", 3).unwrap();
        let mut edges = work.vec("test", 1).unwrap();
        edges.push(shared_edge);
        out.extend([make_batch(t0, edges), occluder, make_batch(t1, Vec::new())]);
        clip_occluded_mesh_edges(&mut out, &work).unwrap();

        let kept: f64 = out[0].front_mesh_edges.iter().map(|e| e.a.distance(e.b)).sum();
        // [0, 45] + [55, 100] = 90.0 pt must survive; only the 10 pt inside the occluder is clipped.
        assert!(
            (kept - 90.0).abs() < 0.5,
            "shared mesh edge was erroneously clipped by same-mesh neighbor: kept={kept:.3} (expected ~90.0)"
        );
        let deferred = defer_opaque_run_edges(out, &work).unwrap();
        assert!(deferred[0].front_mesh_edges.is_empty());
        assert!(deferred[1].front_mesh_edges.is_empty());
        assert!(deferred[2].front_mesh_edges.is_empty());
        assert_eq!(deferred.len(), 4);
        assert!(deferred[3].front_tris.is_empty());
        let deferred_kept: f64 = deferred[3].front_mesh_edges.iter().map(|e| e.a.distance(e.b)).sum();
        assert!((deferred_kept - 90.0).abs() < 0.5);
    }
}
