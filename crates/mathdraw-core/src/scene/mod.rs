use crate::tolerance::ScreenTolerancePt;
pub(crate) mod clip;
pub(crate) mod decal;
mod mesh;
pub(crate) mod order;
mod outline;
mod paint;
pub use paint::*;
mod profile;
mod stroke;
pub use crate::hlr::{Endpoint, StrokeSpan};
pub use stroke::StrokeLimits;
mod workspace;

pub use order::paint_ranks;
use workspace::Workspace;
pub use workspace::{RenderError, Workspace as VisibilityWorkspace};

use mesh::project_mesh_2d;

use glam::{DVec2, DVec3};

use crate::camera::CameraSpec;
use crate::clip_contour::ClipContour2D;
use crate::hlr::CurveSegment2D;
use crate::markers::{
    build_curve_cone_mesh_from_base, eval_cone_marker_pose, eval_polyline_point_tangent, project_screen_marker,
    CurveMarker, Marker3D, MarkerKind, ScreenMarkerSpec,
};
use crate::mesh::TriMesh3D;
use crate::path2d::{Overlay2DLayer, OverlayNode};
use crate::raster_proj::{project_label_3d, Label3D, ProjectedRaster2D};
use crate::silhouette::SilhouettePaths;
use crate::types::{ColorRgba, MaterialSpec, ShadingMode, StrokeStyle, TuningSpec};
use crate::{Decal, HiddenStroke, LineVisibility, Opacity, RenderSpec};
use i_overlay::core::fill_rule::FillRule;
use i_overlay::core::overlay_rule::OverlayRule;
use i_overlay::float::single::SingleFloatOverlay;

#[derive(Clone, Copy, Debug)]
pub struct LightingSpec {
    pub dir: DVec3,
    pub ambient: f32,
    pub diffuse: f32,
}

impl Default for LightingSpec {
    fn default() -> Self {
        Self { dir: DVec3::new(1.0, 1.0, 2.0).normalize(), ambient: 0.32, diffuse: 0.68 }
    }
}

#[derive(Clone, Debug)]
pub struct Curve3D {
    pub points: Vec<DVec3>,
    pub visible_stroke: StrokeStyle,
    pub hidden_stroke: Option<HiddenStroke>,
    pub vertex_colors: Option<Vec<ColorRgba>>,
    pub markers: Vec<CurveMarker>,
}

#[derive(Clone, Debug)]
pub struct SceneMesh {
    pub mesh: TriMesh3D,
    pub material: MaterialSpec,
    pub silhouette_stroke: Option<StrokeStyle>,
    pub hidden_silhouette_stroke: Option<HiddenStroke>,
}

#[derive(Clone, Debug)]
pub struct Scene3D {
    pub meshes: Vec<SceneMesh>,
    pub curves: Vec<Curve3D>,
    pub decals: Vec<std::sync::Arc<Decal>>,
    pub labels: Vec<Label3D>,
    pub markers_3d: Vec<Marker3D>,
    pub overlays_2d: Vec<Overlay2DLayer>,
    pub lighting: LightingSpec,
    pub camera: CameraSpec,
    pub tuning: TuningSpec,
}

#[derive(Clone, Debug)]
pub struct ProjectedTri2D {
    pub p: [DVec2; 3],
    pub depth: f64,
    /// Affine screen-space depth, increasing towards the eye.
    pub depth_key: DVec3,
    /// Original parameter cell retained across projected face splits.
    pub(crate) source_face: u32,
    /// Uniform paint of the original projected face. Visibility splits
    /// interpolate vertex colours but never introduce new uniform paints.
    pub color: ColorRgba,
    pub vertex_colors: [ColorRgba; 3],
    pub front_facing: bool,
}

impl ProjectedTri2D {
    fn mean_color([a, b, c]: [ColorRgba; 3]) -> ColorRgba {
        if a == b && b == c {
            return a;
        }
        ColorRgba::new((a.r + b.r + c.r) / 3., (a.g + b.g + c.g) / 3., (a.b + b.b + c.b) / 3., a.a)
    }

    /// Builds a 2D overlay triangle directly from screen-space coordinates and vertex colors.
    pub fn from_display(p: [DVec2; 3], vertex_colors: [ColorRgba; 3]) -> Self {
        Self {
            p,
            depth: 0.0,
            depth_key: DVec3::ZERO,
            source_face: 0,
            color: Self::mean_color(vertex_colors),
            vertex_colors,
            front_facing: true,
        }
    }
}

/// The visible cells of one painted sheet, with colour interpolated from
/// the owning facet. The last input triangle is nearest the eye.
pub fn visible_sheet(tris: &[ProjectedTri2D], budget: usize) -> Result<Vec<ProjectedTri2D>, RenderError> {
    let mut layers = order::coverage_layers(tris, true, budget)?;
    debug_assert!(layers.len() <= 1);
    Ok(layers.pop().map_or_else(Vec::new, |layer| layer.tris))
}

/// Groups projected facets for compositing. Each group has disjoint interiors,
/// and facets with overlapping interiors retain their original paint order.
pub fn facet_layers(tris: &[ProjectedTri2D], budget: usize) -> Result<Vec<Vec<ProjectedTri2D>>, RenderError> {
    order::facet_layers(tris, budget)
}

#[derive(Clone, Debug)]
pub struct ProjectedEdge2D {
    pub trace: StrokeTrace,
    pub source_face: u32,
    pub a: DVec2,
    pub b: DVec2,
    /// Screen-affine depth at both endpoints, using the same key as projected faces.
    pub depth_key: [f64; 2],
}

#[derive(Clone, Debug)]
pub struct ProjectedMesh2D {
    /// Shared across all paint batches of this source mesh.
    pub surface_ids: std::sync::Arc<Vec<crate::surface::SurfaceId>>,
    pub(crate) source_mesh: usize,
    pub material: MaterialSpec,
    pub back_tris: Vec<ProjectedTri2D>,
    pub front_tris: Vec<ProjectedTri2D>,
    pub back_clip_contours: Vec<ClipContour2D>,
    pub front_clip_contours: Vec<ClipContour2D>,
    pub back_mesh_edges: Vec<ProjectedEdge2D>,
    pub front_mesh_edges: Vec<ProjectedEdge2D>,
    pub avg_depth: f64,
}

#[derive(Clone, Debug)]
pub struct ProjectedOutline2D {
    pub paths: SilhouettePaths,
    pub limits: Vec<StrokeLimits>,
    pub stroke: StrokeStyle,
}

#[derive(Clone, Debug)]
pub struct ProjectedCurve2D {
    /// Even-odd clip for visible ink at arrowhead joins. Empty leaves the viewport unchanged.
    pub visible_clip: Vec<ClipContour2D>,
    pub limits: StrokeLimits,
    pub segments: Vec<CurveSegment2D>,
    pub visible_stroke: StrokeStyle,
}

#[derive(Clone, Debug)]
pub struct ProjectedPoly2D {
    pub tris: Vec<[DVec2; 3]>,
    pub contours: Vec<Vec<DVec2>>,
    pub color: ColorRgba,
    pub front_facing: bool,
}

type WrappedTriDepth = ([DVec2; 3], [f64; 3]);

pub(crate) fn ccw_tri_2d(p0: DVec2, p1: DVec2, p2: DVec2) -> Option<[[f64; 2]; 3]> {
    let area2 = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x);
    if area2.abs() < ScreenTolerancePt::WRAPPED_DOUBLE_AREA_MIN_PT2 {
        return None;
    }
    if area2 > 0.0 {
        Some([[p0.x, p0.y], [p1.x, p1.y], [p2.x, p2.y]])
    } else {
        Some([[p0.x, p0.y], [p2.x, p2.y], [p1.x, p1.y]])
    }
}

pub(crate) fn tri_bbox_2d(p: &[DVec2; 3]) -> (DVec2, DVec2) {
    let mn = p[0].min(p[1]).min(p[2]);
    let mx = p[0].max(p[1]).max(p[2]);
    (mn, mx)
}

pub(crate) fn dissolve_tris_to_contours(tris: &[[DVec2; 3]]) -> Vec<Vec<DVec2>> {
    if tris.is_empty() {
        return Vec::new();
    }
    let mut flat_tris: Vec<[[f64; 2]; 3]> = Vec::with_capacity(tris.len());
    for t in tris {
        if let Some(tri) = ccw_tri_2d(t[0], t[1], t[2]) {
            flat_tris.push([tri[0], tri[1], tri[2]]);
        }
    }
    if flat_tris.is_empty() {
        return Vec::new();
    }
    let subj_refs: Vec<&[[f64; 2]]> = flat_tris.iter().map(|t| t.as_slice()).collect();
    let shapes =
        i_overlay::float::overlay::FloatOverlay::with_subj(&subj_refs).overlay(OverlayRule::Union, FillRule::NonZero);
    let mut contours = Vec::new();
    for shape in shapes {
        for ring in shape {
            if ring.len() >= 3 {
                contours.push(ring.into_iter().map(|[x, y]| DVec2::new(x, y)).collect());
            }
        }
    }
    contours
}

impl Scene3D {
    fn project_all_labels_and_markers(
        &self,
        panel: &mut Projection,
        ctx: &crate::VisibilityContext,
        cover: &order::Cover,
    ) {
        let viewport_pt = panel.viewport_pt;
        let mut marker = |spec: ScreenMarkerSpec<'_>, depth: bool, source: Source| {
            let mut normal = vec![];
            let mut hidden = vec![];
            project_screen_marker(&spec, ctx, depth, &mut normal, &mut hidden);
            if !depth {
                if !normal.is_empty() {
                    panel.labels.push(Paint::new(source, Ink::Polys(normal.into())));
                }
                return;
            }
            if hidden.is_empty() {
                panel.vectors(cover.end, source, 1., normal);
                return;
            }
            let Some((p, z)) = ctx.camera.project_point(spec.pos, ctx.viewport_pt) else {
                return;
            };
            let (slot, t) = cover.at(p, z, None);
            if t > 0. && slot < cover.end {
                panel.vectors(slot, source, 1., hidden);
            }
        };
        for (ci, c) in self.curves.iter().enumerate() {
            for (mi, mk) in c.markers.iter().enumerate() {
                let MarkerKind::ScreenAsset { tip, ref asset, width_pt, height_pt, color } = mk.kind else { continue };
                let Some((pos, tan)) = eval_polyline_point_tangent(&c.points, mk.position) else { continue };
                marker(
                    ScreenMarkerSpec {
                        tip,
                        pos,
                        tangent: Some(if tip && mk.position == 0. { -tan } else { tan }),
                        asset,
                        width_pt,
                        height_pt,
                        color_override: color,
                    },
                    true,
                    Source::new(SourceNode::Curve(ci), PaintRole::Marker).child(mi),
                );
            }
        }
        for (mi, m3) in self.markers_3d.iter().enumerate() {
            marker(
                ScreenMarkerSpec {
                    tip: false,
                    pos: m3.position,
                    tangent: None,
                    asset: &m3.asset,
                    width_pt: m3.width_pt,
                    height_pt: m3.height_pt,
                    color_override: m3.color,
                },
                m3.depth_test,
                Source::new(SourceNode::Marker(mi), PaintRole::Marker),
            );
        }
        for (i, label) in self.labels.iter().enumerate() {
            if let Some(stamp) = project_label_3d(label, &self.camera, viewport_pt) {
                let source = Source::new(SourceNode::Label(i), PaintRole::Label);
                panel.labels.push(Paint::new(source, Ink::Stamp(stamp.into())));
            }
        }
    }

    fn mesh_sources(&self) -> Vec<Source> {
        let mut nodes: Vec<_> =
            (0..self.meshes.len()).map(|i| Source::new(SourceNode::Mesh(i), PaintRole::Surface)).collect();
        for (ci, c) in self.curves.iter().enumerate() {
            for (mi, _) in c.markers.iter().enumerate().filter(|(_, m)| matches!(m.kind, MarkerKind::Cone3D { .. })) {
                nodes.push(Source::new(SourceNode::Curve(ci), PaintRole::Marker).child(mi));
            }
        }
        nodes
    }

    pub(crate) fn project_meshes(
        &self,
        options: RenderSpec,
        all: &[&SceneMesh],
        vp: (f64, f64),
    ) -> Result<Vec<ProjectedMesh2D>, RenderError> {
        self.project_meshes_profiled(options, all, vp, &mut None)
    }

    fn project_meshes_profiled(
        &self,
        options: RenderSpec,
        all: &[&SceneMesh],
        vp: (f64, f64),
        prof: &mut Option<profile::VisibilityProfile>,
    ) -> Result<Vec<ProjectedMesh2D>, RenderError> {
        let mut lap = profiler();
        let faces = all.iter().map(|s| s.mesh.indices.len()).sum();
        let work = Workspace::new(self.tuning.max_visibility_memory_bytes, faces);
        let mut meshes = work.vec("projected meshes", all.len())?;
        for (i, sm) in all.iter().enumerate() {
            let mut projected = project_mesh_2d(i, sm, self, vp, &work)?;
            if let Some(fog) = options.fog.filter(|f| f.valid()) {
                mesh::apply_fog(&mut projected, fog, self.camera.is_orthographic());
            }
            meshes.push(projected);
        }
        lap("projection");
        if let Some(pr) = prof.as_mut() {
            pr.raw_projected_tris = meshes.iter().map(|m| m.front_tris.len() + m.back_tris.len()).sum();
        }
        let result = order::order(meshes, &work, prof);
        if let Some(pr) = prof.as_mut() {
            pr.temp_mem_bytes = work.peak.get();
            pr.fragments = work.fragments.get();
        }
        lap("order");
        result
    }

    pub fn render_2d(&self, viewport_pt: (f64, f64)) -> Result<RenderedScene2D, RenderError> {
        self.render_with(viewport_pt, RenderSpec::default())
    }
    pub(crate) fn heads(&self) -> Result<Vec<SceneMesh>, crate::surface::TransformError> {
        for obj in &self.meshes {
            obj.mesh.validate().map_err(crate::surface::TransformError::InvalidMesh)?;
        }
        let mut cone_meshes = Vec::new();
        for c in &self.curves {
            for mk in &c.markers {
                let MarkerKind::Cone3D { radius, length, color, align } = mk.kind else { continue };
                let (base_pos, dir, eff_len) = eval_cone_marker_pose(&c.points, mk.position, length, align)
                    .ok_or(crate::surface::TransformError::SingularOrIllConditioned)?;
                cone_meshes.push(build_curve_cone_mesh_from_base(base_pos, dir, radius, eff_len, color)?);
            }
        }
        Ok(cone_meshes)
    }
    pub fn render_with(&self, viewport_pt: (f64, f64), options: RenderSpec) -> Result<RenderedScene2D, RenderError> {
        let cone_meshes = self.heads()?;
        let clipped: Vec<_> =
            self.meshes.iter().chain(&cone_meshes).map(|sm| clip::clipped(sm, &self.camera)).collect();
        let all_meshes: Vec<_> = clipped.iter().map(|sm| sm.as_ref()).collect();
        let occluders: Vec<_> =
            all_meshes.iter().filter(|sm| sm.material.base_color.a > 0.).map(|sm| &sm.mesh).collect();
        let mut vis_prof = profile::VisibilityProfile::from_env();
        let mut meshes = self.project_meshes_profiled(options, &all_meshes, viewport_pt, &mut vis_prof)?;
        let mut lap = profiler();
        let vis_ctx = crate::VisibilityContext::for_scene(self, &occluders, viewport_pt);
        lap("curve_index");
        let mut panel = Projection::new(viewport_pt);
        let translucent = meshes.iter().any(|m| Opacity::of(m.material.base_color.a) == Opacity::Translucent);
        let cover = order::Cover::new(
            &meshes,
            &all_meshes,
            self,
            !self.decals.is_empty()
                || (translucent
                    && (!self.curves.is_empty()
                        || self.markers_3d.iter().any(|m| m.depth_test)
                        || all_meshes
                            .iter()
                            .any(|m| matches!(m.hidden_silhouette_stroke, Some(HiddenStroke::InScene(_)))))),
        );
        lap("cover");
        decal::render(&mut panel, &self.decals, &cover, &self.camera, self.tuning.raster_max_px);
        lap("decal");
        let sources = self.mesh_sources();
        let rims = stroke::Rims::new(&meshes, &all_meshes);
        outline::render(&mut panel, &rims, &sources, &vis_ctx, &cover, options.outline_visibility);
        lap("outlines");
        stroke::render(&mut panel, &self.curves, &rims, &vis_ctx, &cover, options.curve_visibility)?;
        let cuts = rims.edge_contacts();
        for (mesh, front, i, limits) in cuts {
            let m = &mut meshes[mesh];
            let edges = if front { &mut m.front_mesh_edges } else { &mut m.back_mesh_edges };
            edges[i].trace.limits = limits;
        }
        lap("hlr");
        let fin_t = profile::start_timer(&vis_prof);
        meshes.iter_mut().for_each(order::finish);
        if let Some(pr) = vis_prof.as_mut() {
            pr.finish_us = fin_t.map_or(0, |t| t.elapsed().as_micros());
            pr.clip_contours = meshes.iter().map(|m| m.front_clip_contours.len() + m.back_clip_contours.len()).sum();
        }
        self.project_all_labels_and_markers(&mut panel, &vis_ctx, &cover);
        lap("finish");
        if let Some(pr) = vis_prof.as_ref() {
            let vertices: usize = all_meshes.iter().map(|s| s.mesh.vertices.len()).sum();
            let faces: usize = all_meshes.iter().map(|s| s.mesh.indices.len()).sum();
            let projected: usize = meshes.iter().map(|s| s.front_tris.len() + s.back_tris.len()).sum();
            let runs: usize = panel
                .placed
                .iter()
                .filter_map(|(_, p)| match &p.ink {
                    Ink::Curve(c) => Some(c.segments.len()),
                    _ => None,
                })
                .sum();
            eprintln!("profile vertices={vertices} faces={faces} projected={projected} runs={runs}");
            pr.emit(projected);
        }
        let mut panel = panel.assemble(meshes, self.tuning, options.background, |i| sources[i].clone());
        for layer in &self.overlays_2d {
            panel.push_overlay(layer.clone());
        }
        Ok(panel)
    }
}

fn profiler() -> impl FnMut(&str) {
    let mut start = std::env::var_os("MATHDRAW_PROFILE").map(|_| std::time::Instant::now());
    move |stage| {
        if let Some(t) = &mut start {
            eprintln!("profile {stage}_us={}", t.elapsed().as_micros());
            *t = std::time::Instant::now();
        }
    }
}

#[cfg(test)]
mod scene_ordering_tests {
    use super::*;
    use crate::solids::build_polyhedron;
    use crate::TransparencyMode;

    #[test]
    fn planar_translucent_wall_sorts_in_front_of_opaque_cube() {
        let cam = CameraSpec::orthographic(DVec3::new(10.0, -10.0, 10.0), DVec3::new(2.0, 3.5, 0.8), 4.0);
        let mut scene = Scene3D {
            meshes: Vec::new(),
            curves: Vec::new(),
            decals: vec![],
            labels: Vec::new(),
            markers_3d: Vec::new(),
            overlays_2d: Vec::new(),
            lighting: LightingSpec::default(),
            camera: cam,
            tuning: TuningSpec::default(),
        };
        // Large translucent front wall at x = 4.1 spanning y in [0, 7.2] (centroid y = 3.6, deep!)
        let wall = build_polyhedron(
            &[
                DVec3::new(4.1, 0.0, 0.0),
                DVec3::new(4.1, 7.2, 0.0),
                DVec3::new(4.1, 7.2, 2.0),
                DVec3::new(4.1, 0.0, 2.0),
            ],
            &[vec![0, 1, 2, 3]],
        )
        .unwrap();
        // Small opaque cube at x in [3.0, 4.0], y in [0.0, 1.4] (strictly behind x = 4.1, closer centroid!)
        let cube = build_polyhedron(
            &[
                DVec3::new(3.0, 0.0, 0.0),
                DVec3::new(4.0, 0.0, 0.0),
                DVec3::new(4.0, 1.4, 0.0),
                DVec3::new(3.0, 1.4, 0.0),
                DVec3::new(3.0, 0.0, 1.0),
                DVec3::new(4.0, 0.0, 1.0),
                DVec3::new(4.0, 1.4, 1.0),
                DVec3::new(3.0, 1.4, 1.0),
            ],
            &[
                vec![0, 3, 2, 1],
                vec![4, 5, 6, 7],
                vec![0, 1, 5, 4],
                vec![1, 2, 6, 5],
                vec![2, 3, 7, 6],
                vec![3, 0, 4, 7],
            ],
        )
        .unwrap();
        let wall_mat = MaterialSpec {
            base_color: ColorRgba::new(0.6, 0.36, 0.12, 0.55),
            back_color: None,
            specular: 0.05,
            shininess: 16.0,
            crease_angle_deg: 30.0,
            cel_bands: None,
            mesh_edge: None,
            transparency: TransparencyMode::PerSheetGroup,
            shading: ShadingMode::Gouraud,
        };
        let cube_mat = MaterialSpec {
            base_color: ColorRgba::new(0.95, 0.95, 0.95, 1.0),
            back_color: None,
            specular: 0.05,
            shininess: 16.0,
            crease_angle_deg: 30.0,
            cel_bands: None,
            mesh_edge: None,
            transparency: TransparencyMode::PerSheetGroup,
            shading: ShadingMode::Gouraud,
        };

        scene.meshes.push(SceneMesh {
            mesh: wall,
            material: wall_mat,
            silhouette_stroke: None,
            hidden_silhouette_stroke: None,
        });
        scene.meshes.push(SceneMesh {
            mesh: cube,
            material: cube_mat,
            silhouette_stroke: Some(StrokeStyle::solid(ColorRgba::new(0.1, 0.1, 0.1, 1.0), 0.7)),
            hidden_silhouette_stroke: None,
        });

        let rendered = scene.render_2d((300.0, 240.0)).unwrap();
        assert_eq!(rendered.meshes().count(), 2);
        // Opaque cube (alpha == 1.0) MUST be drawn before the translucent front wall (alpha < 1.0).
        assert!(rendered.meshes().next().unwrap().material.base_color.a >= 0.999);
        assert!(rendered.meshes().nth(1).unwrap().material.base_color.a < 0.999);
        // Opaque cube's visible silhouettes MUST NOT be occluded by the translucent front wall.
        assert!(
            rendered.outlines().any(|o| !o.paths.is_empty()),
            "opaque cube behind translucent wall must retain visible silhouettes"
        );
    }

    #[test]
    fn interlocking_shells_decompose_into_front_back_sheets_without_triangle_explosion() {
        let cam = CameraSpec::orthographic(DVec3::new(0.0, 0.0, 12.0), DVec3::ZERO, 4.0);
        let make_box = |r: f64| {
            build_polyhedron(
                &[
                    DVec3::new(-r, -r, -r),
                    DVec3::new(r, -r, -r),
                    DVec3::new(r, r, -r),
                    DVec3::new(-r, r, -r),
                    DVec3::new(-r, -r, r),
                    DVec3::new(r, -r, r),
                    DVec3::new(r, r, r),
                    DVec3::new(-r, r, r),
                ],
                &[
                    vec![0, 3, 2, 1],
                    vec![4, 5, 6, 7],
                    vec![0, 1, 5, 4],
                    vec![1, 2, 6, 5],
                    vec![2, 3, 7, 6],
                    vec![3, 0, 4, 7],
                ],
            )
            .unwrap()
        };
        let outer = make_box(2.0);
        let inner = make_box(0.8);
        let outer_mat = MaterialSpec {
            base_color: ColorRgba::new(0.2, 0.5, 0.9, 0.5),
            back_color: None,
            specular: 0.1,
            shininess: 16.0,
            crease_angle_deg: 30.0,
            cel_bands: None,
            mesh_edge: None,
            transparency: TransparencyMode::PerSheetGroup,
            shading: ShadingMode::Faceted,
        };
        let inner_mat = MaterialSpec { base_color: ColorRgba::new(0.9, 0.2, 0.2, 1.0), ..outer_mat.clone() };
        let scene = Scene3D {
            meshes: vec![
                SceneMesh { mesh: outer, material: outer_mat, silhouette_stroke: None, hidden_silhouette_stroke: None },
                SceneMesh { mesh: inner, material: inner_mat, silhouette_stroke: None, hidden_silhouette_stroke: None },
            ],
            curves: Vec::new(),
            decals: Vec::new(),
            labels: Vec::new(),
            markers_3d: Vec::new(),
            overlays_2d: Vec::new(),
            lighting: LightingSpec::default(),
            camera: cam,
            tuning: TuningSpec::default(),
        };
        let rendered = scene.render_2d((240.0, 240.0)).unwrap();
        let projected = rendered.meshes().collect::<Vec<_>>();
        let [solid, back, front] = projected.as_slice() else { panic!("expected base and two glass sheets") };
        assert_eq!(solid.material.base_color.a, 1.);
        assert!(back.front_tris.is_empty() && front.back_tris.is_empty());
        let area = |tris: &[ProjectedTri2D]| {
            tris.iter()
                .map(|t| {
                    let [a, b, c] = t.p;
                    0.5 * (b - a).perp_dot(c - a).abs()
                })
                .sum::<f64>()
        };
        // The front window is intact. The back window has a square hole
        // exactly the size of the solid box, at 30 pt per world unit.
        assert!((area(&solid.front_tris) - 48. * 48.).abs() < 1e-6);
        assert!((area(&front.front_tris) - 120. * 120.).abs() < 1e-6);
        assert!((area(&back.back_tris) - (120. * 120. - 48. * 48.)).abs() < 1e-6);
        let total: usize = rendered.meshes().map(|m| m.front_tris.len() + m.back_tris.len()).sum();
        assert!(total <= 36, "only the back pane needs local retriangulation: {total}");
    }

    #[test]
    fn crossing_translucent_quads_split_at_the_depth_exchange() {
        let cam = CameraSpec::orthographic(DVec3::new(0.0, 0.0, 10.0), DVec3::ZERO, 6.0);
        let quad = |pts: [DVec3; 4]| {
            let mut m = TriMesh3D::new();
            m.vertices =
                pts.into_iter().map(|pos| crate::mesh::MeshVertex { pos, normal: DVec3::Z, uv: DVec2::ZERO }).collect();
            m.indices = vec![[0, 1, 2], [0, 2, 3]];
            m
        };
        // Neither ordering of the two whole quads is valid over the entire overlap.
        let q1 = quad([
            DVec3::new(-1.5, -1.0, -1.0),
            DVec3::new(1.5, -1.0, 1.0),
            DVec3::new(1.5, 1.0, 1.0),
            DVec3::new(-1.5, 1.0, -1.0),
        ]);
        let q2 = quad([
            DVec3::new(-1.5, -1.0, 1.0),
            DVec3::new(1.5, -1.0, -1.0),
            DVec3::new(1.5, 1.0, -1.0),
            DVec3::new(-1.5, 1.0, 1.0),
        ]);
        let mat = MaterialSpec {
            base_color: ColorRgba::new(0.2, 0.6, 0.9, 0.6),
            back_color: None,
            specular: 0.1,
            shininess: 16.0,
            crease_angle_deg: 30.0,
            cel_bands: None,
            mesh_edge: None,
            transparency: TransparencyMode::PerSheetGroup,
            shading: ShadingMode::Faceted,
        };
        let scene = Scene3D {
            meshes: vec![
                SceneMesh { mesh: q1, material: mat.clone(), silhouette_stroke: None, hidden_silhouette_stroke: None },
                SceneMesh { mesh: q2, material: mat, silhouette_stroke: None, hidden_silhouette_stroke: None },
            ],
            curves: Vec::new(),
            decals: Vec::new(),
            labels: Vec::new(),
            markers_3d: Vec::new(),
            overlays_2d: Vec::new(),
            lighting: LightingSpec::default(),
            camera: cam,
            tuning: TuningSpec::default(),
        };
        let rendered = scene.render_2d((240.0, 240.0)).unwrap();
        let total_tris: usize = rendered.meshes().map(|m| m.front_tris.len() + m.back_tris.len()).sum();
        assert!(total_tris > 4, "crossing quads require local splitting, got {total_tris}");
    }
}
