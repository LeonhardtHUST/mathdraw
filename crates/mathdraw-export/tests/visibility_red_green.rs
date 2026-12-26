//! Independent depth readback of the three visibility audit fixtures.
//! The reference uses the input mesh and camera, never the ordered fragments.

use glam::{DVec2, DVec3};
use mathdraw_core::mesh::MeshVertex;
use mathdraw_core::scene::{LightingSpec, RenderedScene2D, Scene3D, SceneMesh};
use mathdraw_core::{CameraSpec, ColorRgba, MaterialSpec, ShadingMode, TransparencyMode, TriMesh3D, TuningSpec};
use mathdraw_export::pdf::{write_vector_pdf, PdfTextMode};
use mathdraw_export::ViewportPanel;
use std::path::PathBuf;

fn tri_bary_and_min_edge_dist(pt: DVec2, p: &[DVec2; 3]) -> Option<(DVec3, f64)> {
    let area = (p[1] - p[0]).perp_dot(p[2] - p[0]);
    if area.abs() < 1e-8 {
        return None;
    }
    let v = pt - p[0];
    let b = v.perp_dot(p[2] - p[0]) / area;
    let c = (p[1] - p[0]).perp_dot(v) / area;
    let a = 1.0 - b - c;
    if a < -1e-7 || b < -1e-7 || c < -1e-7 {
        return None;
    }
    let sign = if area > 0.0 { 1.0 } else { -1.0 };
    let mut min_dist = f64::INFINITY;
    for k in 0..3 {
        let e0 = p[k];
        let e = p[(k + 1) % 3] - e0;
        let len = e.length();
        if len < 1e-9 {
            return None;
        }
        let d = (e.perp_dot(pt - e0) * sign) / len;
        if d < min_dist {
            min_dist = d;
        }
    }
    Some((DVec3::new(a, b, c), min_dist))
}

fn affine_depth_key(depths: [f64; 3], perspective: bool) -> DVec3 {
    let z = DVec3::from_array(depths);
    if perspective {
        z.recip()
    } else {
        -z
    }
}

struct Grid {
    step: DVec2,
    width: usize,
    height: usize,
}

impl Grid {
    fn sample(&self, tri: [DVec2; 3], z: DVec3, mut write: impl FnMut(usize, f64, f64)) {
        let [a, b, c] = tri.map(|p| p / self.step);
        let lo = a.min(b).min(c).floor().max(DVec2::ZERO);
        let hi = a.max(b).max(c).ceil().min(DVec2::new(self.width as f64, self.height as f64));
        for y in lo.y as usize..hi.y as usize {
            for x in lo.x as usize..hi.x as usize {
                let p = (DVec2::new(x as f64, y as f64) + DVec2::splat(0.5)) * self.step;
                if let Some((w, margin)) = tri_bary_and_min_edge_dist(p, &tri) {
                    write(y * self.width + x, w.dot(z), margin);
                }
            }
        }
    }

    fn reference(&self, scene: &Scene3D, vp: (f64, f64)) -> Vec<(f64, f64)> {
        let mut hit = vec![(f64::NEG_INFINITY, 0.); self.width * self.height];
        let perspective = !scene.camera.is_orthographic();
        let faces = scene.meshes.iter().flat_map(|sm| sm.mesh.indices.iter().map(move |t| (&sm.mesh, t)));
        for (mesh, tri) in faces {
            let points = tri.map(|i| scene.camera.project_point(mesh.vertices[i].pos, vp).unwrap());
            let key = affine_depth_key(points.map(|p| p.1), perspective);
            self.sample(points.map(|p| p.0), key, |i, z, d| {
                if z > hit[i].0 {
                    hit[i] = (z, d);
                }
            });
        }
        hit
    }
}

fn verify(scene: &Scene3D, rendered: &RenderedScene2D, width: usize, height: usize) {
    let vp = rendered.viewport_pt;
    let grid = Grid { step: DVec2::new(vp.0 / width as f64, vp.1 / height as f64), width, height };
    let expected = grid.reference(scene, vp);
    let mut actual = vec![f64::NEG_INFINITY; width * height];
    for mesh in &rendered.meshes {
        for tri in mesh.back_tris.iter().chain(&mesh.front_tris) {
            grid.sample(tri.p, tri.depth_key, |i, z, _| actual[i] = z);
        }
    }
    // Retain the published audit margin, and also check close to edges
    // with a tighter depth tolerance in both directions.
    for (margin, tolerance) in [(0.40, 1e-4), (0.02, 1e-8)] {
        let mut count = 0;
        let mut errors = 0;
        for (&(z, d), &painted) in expected.iter().zip(&actual) {
            if !z.is_finite() || d < margin {
                continue;
            }
            count += 1;
            errors += usize::from(!painted.is_finite() || (z - painted).abs() > tolerance * z.abs().max(1.));
        }
        eprintln!("margin={margin} interior={count} errors={errors}");
        assert!(count > 1000, "empty or undersampled coverage");
        assert_eq!(errors, 0, "misordered or missing samples among {count} at margin {margin}");
    }
}

fn dump_pdf_if_requested(filename: &str, rendered: &RenderedScene2D) {
    let Ok(dir) = std::env::var("MATHDRAW_DUMP_RED_PDF_DIR") else { return };
    let path = PathBuf::from(dir).join(filename);
    let panels = [ViewportPanel { scene: rendered, offset_x_pt: 0.0, offset_y_pt: 0.0 }];
    let (w, h) = rendered.viewport_pt;
    let (pdf_bytes, _) =
        write_vector_pdf(w as f32, h as f32, &panels, PdfTextMode::PdfOutlines).expect("export red-light PDF");
    std::fs::write(&path, &pdf_bytes).expect("write red-light PDF");
    eprintln!("wrote {} ({} bytes)", path.display(), pdf_bytes.len());
}

fn gouraud_opaque_mat() -> MaterialSpec {
    MaterialSpec {
        base_color: ColorRgba::rgb(1.0, 1.0, 1.0),
        back_color: None,
        specular: 0.25,
        shininess: 24.0,
        crease_angle_deg: 45.0,
        cel_bands: None,
        mesh_edge: None,
        transparency: TransparencyMode::PerSheetGroup,
        shading: ShadingMode::Gouraud,
    }
}

fn object(mesh: TriMesh3D) -> SceneMesh {
    SceneMesh { mesh, material: gouraud_opaque_mat(), silhouette_stroke: None, hidden_silhouette_stroke: None }
}

fn view(camera: CameraSpec, meshes: Vec<SceneMesh>) -> Scene3D {
    Scene3D {
        meshes,
        camera,
        curves: vec![],
        decals: vec![],
        labels: vec![],
        markers_3d: vec![],
        overlays_2d: vec![],
        lighting: LightingSpec::default(),
        tuning: TuningSpec::default(),
    }
}

fn faces_camera(mesh: &TriMesh3D, tri: [usize; 3], eye: DVec3) -> bool {
    let [a, b, c] = tri.map(|i| mesh.vertices[i].pos);
    (b - a).cross(c - a).dot(eye - (a + b + c) / 3.) > 0.
}

fn append_curved_tube(
    mesh: &mut TriMesh3D,
    colors: &mut Vec<[f32; 3]>,
    pts: &[DVec3],
    radius: f64,
    n_sides: usize,
    rgb: [f32; 3],
    cam_eye: DVec3,
) {
    let n_pts = pts.len();
    assert!(n_pts >= 2);
    let mut tangents = Vec::with_capacity(n_pts);
    for i in 0..n_pts {
        let t = if i == 0 {
            pts[1] - pts[0]
        } else if i + 1 == n_pts {
            pts[i] - pts[i - 1]
        } else {
            pts[i + 1] - pts[i - 1]
        };
        tangents.push(t.normalize());
    }
    let ref0 = if tangents[0].z.abs() < 0.9 { DVec3::Z } else { DVec3::X };
    let mut u = tangents[0].cross(ref0).normalize();
    let mut v = tangents[0].cross(u).normalize();
    let base_idx = mesh.vertices.len();

    for i in 0..n_pts {
        if i > 0 {
            let t = tangents[i];
            let u_proj = u - t * u.dot(t);
            u = if u_proj.length() > 1e-6 { u_proj.normalize() } else { t.cross(DVec3::Z).normalize() };
            v = t.cross(u).normalize();
        }
        for j in 0..n_sides {
            let ang = std::f64::consts::TAU * (j as f64) / (n_sides as f64);
            let n_dir = (u * ang.cos() + v * ang.sin()).normalize();
            let pos = pts[i] + n_dir * radius;
            mesh.vertices.push(MeshVertex { pos, normal: n_dir, uv: DVec2::ZERO });
            colors.push(rgb);
        }
    }

    for i in 0..(n_pts - 1) {
        let r0 = base_idx + i * n_sides;
        let r1 = base_idx + (i + 1) * n_sides;
        for j in 0..n_sides {
            let jn = (j + 1) % n_sides;
            let tris = [[r0 + j, r1 + jn, r1 + j], [r0 + j, r0 + jn, r1 + jn]];
            let visible = tris.map(|t| faces_camera(mesh, t, cam_eye));
            mesh.indices.extend(tris.into_iter().zip(visible).filter_map(|(t, front)| front.then_some(t)));
        }
    }
}

fn tube_fixture(separated: bool) -> Scene3D {
    let cam_eye = DVec3::new(0.0, -9.2, 3.2);
    let cam = CameraSpec::perspective(cam_eye, DVec3::ZERO, 36.0);
    let mut mesh = TriMesh3D::new();
    let mut colors = Vec::new();
    // The audit fixture offsets the curves along the view ray. The
    // separated variant additionally guarantees Euclidean clearance.
    let r_hero = 0.24;
    let view_dir = -cam_eye.normalize();
    let shift = view_dir * (if separated { 3.6 } else { 2.30 } * r_hero);
    let front_count = if separated { 4 } else { 5 };
    let points = |n, second, offset| {
        (0..n)
            .map(|s| {
                let t = -1.0 + 2.0 * s as f64 / (n - 1) as f64;
                let p = if second {
                    DVec3::new(2.6 * t, -2.8 * t, -0.65 + 0.22 * (2.0 * t).cos())
                } else {
                    DVec3::new(2.6 * t, 2.8 * t, 0.55 + 0.22 * (2.0 * t).sin())
                };
                p + offset
            })
            .collect::<Vec<_>>()
    };
    let pts_front = points(front_count, false, DVec3::ZERO);
    let pts_back = points(140, false, shift - DVec3::Z * 0.06);
    append_curved_tube(&mut mesh, &mut colors, &pts_front, r_hero, 12, [0.96, 0.86, 0.38], cam_eye);
    append_curved_tube(&mut mesh, &mut colors, &pts_back, r_hero, 12, [0.16, 0.28, 0.84], cam_eye);
    if separated {
        // Both polylines project to parallel lines in XY. The separating
        // plane is independent of their Z coordinates and tessellation.
        let normal = DVec3::new(-2.8, 2.6, 0.).normalize();
        assert!(shift.dot(normal) > 2. * r_hero);
    } else {
        let front = points(front_count, true, DVec3::ZERO);
        let back = points(140, true, shift + DVec3::Z * 0.06);
        append_curved_tube(&mut mesh, &mut colors, &front, r_hero, 12, [0.92, 0.96, 0.98], cam_eye);
        append_curved_tube(&mut mesh, &mut colors, &back, r_hero, 12, [0.78, 0.20, 0.32], cam_eye);
    }

    // Additional parallel tubes put a single mesh above the former limit.
    let r_bg = 0.08;
    let bg_spacing = 2.6 * r_bg;
    for idx in 0..14usize {
        let row = (idx / 7) as f64;
        let col = (idx % 7) as f64 - 3.0;
        let mut pts = Vec::with_capacity(210);
        for s in 0..210usize {
            let t = -1.0 + 2.0 * (s as f64) / 209.0;
            let p = DVec3::new(
                3.1 * t,
                (if separated { 5.0 } else { 1.8 }) + row * bg_spacing,
                col * bg_spacing * 1.45 - 0.15,
            );
            pts.push(p);
        }
        let rgb = if idx % 2 == 0 { [0.22, 0.30, 0.48] } else { [0.34, 0.42, 0.58] };
        append_curved_tube(&mut mesh, &mut colors, &pts, r_bg, 12, rgb, cam_eye);
    }

    mesh.vertex_colors = Some(colors);
    let tri_count = mesh.indices.len();
    assert!(tri_count > 34_000, "fixture 1 must exceed 32k single-mesh threshold, got {tri_count}");

    view(cam, vec![object(mesh)])
}

#[test]
fn single_mesh_parallel_tubes() {
    let scene = tube_fixture(false);
    let mut rendered = scene.render_2d((420., 420.)).unwrap();
    rendered.background = Some(ColorRgba::rgb(0.08, 0.08, 0.11));
    dump_pdf_if_requested("red_1_single_mesh_36k_flip.pdf", &rendered);
    verify(&scene, &rendered, 360, 360);
}

#[test]
fn separated_tubes_preserve_depth_across_mesh_boundaries() {
    let mut scene = tube_fixture(true);
    let vp = (420., 420.);
    verify(&scene, &scene.render_2d(vp).unwrap(), 360, 360);
    let mut front = scene.meshes[0].clone();
    let back = &mut scene.meshes[0];
    let start = back.mesh.indices.partition_point(|tri| tri[0] < 4 * 12);
    assert!(start > 0 && start < back.mesh.indices.len());
    front.mesh.indices.truncate(start);
    back.mesh.indices.drain(..start);
    scene.meshes.push(front);
    verify(&scene, &scene.render_2d(vp).unwrap(), 360, 360);
}

fn push_quad(mesh: &mut TriMesh3D, colors: &mut Vec<[f32; 3]>, p: [DVec3; 4], rgb: [f32; 3]) {
    let n = (p[1] - p[0]).cross(p[2] - p[0]).normalize_or_zero();
    let b = mesh.vertices.len();
    for pos in p {
        mesh.vertices.push(MeshVertex { pos, normal: n, uv: DVec2::ZERO });
        colors.push(rgb);
    }
    mesh.indices.push([b, b + 1, b + 2]);
    mesh.indices.push([b, b + 2, b + 3]);
}

#[test]
fn dense_penetration_and_three_cycle() {
    let vp = (480.0, 320.0);
    let cam = CameraSpec::orthographic(DVec3::new(0.0, 0.0, 12.0), DVec3::ZERO, 6.2);

    let mut mesh = TriMesh3D::new();
    let mut colors = Vec::new();

    // Left half (x in [-4.5, -1.0]): vertical coral strip z = 0.0 penetrated by 40 tilted cyan fins
    push_quad(
        &mut mesh,
        &mut colors,
        [
            DVec3::new(-3.8, -2.6, 0.0),
            DVec3::new(-1.6, -2.6, 0.0),
            DVec3::new(-1.6, 2.6, 0.0),
            DVec3::new(-3.8, 2.6, 0.0),
        ],
        [0.92, 0.36, 0.24], // coral orange
    );
    let n_blades = 40usize;
    for k in 0..n_blades {
        let y_mid = -2.38 + 4.76 * (k as f64) / ((n_blades - 1) as f64);
        let dy = 0.052;
        let tilt = if k % 2 == 0 { 0.14 } else { -0.14 };
        // Each blade penetrates the same pair of coral triangles along a distinct line.
        let rgb = if k % 2 == 0 { [0.16, 0.78, 0.90] } else { [0.14, 0.48, 0.88] };
        push_quad(
            &mut mesh,
            &mut colors,
            [
                DVec3::new(-4.15, y_mid - dy - tilt, -0.55),
                DVec3::new(-1.25, y_mid - dy + tilt, -0.55),
                DVec3::new(-1.25, y_mid + dy + tilt, 0.55),
                DVec3::new(-4.15, y_mid + dy - tilt, 0.55),
            ],
            rgb,
        );
    }

    // Right half (centered at x = +2.1, y = 0.0): intra-mesh 3-cycle pinwheel
    let cx = 2.1_f64;
    let base_tri = [DVec2::new(-1.85, 0.35), DVec2::new(1.85, 0.35), DVec2::new(0.0, 1.55)];
    let cycle_colors = [[0.92, 0.22, 0.28], [0.22, 0.78, 0.38], [0.24, 0.46, 0.94]];
    for (k, rgb) in cycle_colors.into_iter().enumerate() {
        let ang = (k as f64) * std::f64::consts::TAU / 3.0;
        let (s, c) = ang.sin_cos();
        let rot = |v: DVec2| DVec2::new(c * v.x - s * v.y, s * v.x + c * v.y);
        let p0 = rot(base_tri[0]);
        let p1 = rot(base_tri[1]);
        let p2 = rot(base_tri[2]);
        let pts =
            [DVec3::new(cx + p0.x, p0.y, 1.2), DVec3::new(cx + p1.x, p1.y, -1.2), DVec3::new(cx + p2.x, p2.y, 0.0)];
        let n = (pts[1] - pts[0]).cross(pts[2] - pts[0]).normalize_or_zero();
        let b = mesh.vertices.len();
        for pos in pts {
            mesh.vertices.push(MeshVertex { pos, normal: n, uv: DVec2::ZERO });
            colors.push(rgb);
        }
        mesh.indices.push([b, b + 1, b + 2]);
    }

    mesh.vertex_colors = Some(colors);
    assert_eq!(mesh.indices.len(), 85);
    let scene = view(cam, vec![object(mesh)]);
    let mut rendered = scene.render_2d(vp).unwrap();
    rendered.background = Some(ColorRgba::rgb(0.96, 0.96, 0.98));
    dump_pdf_if_requested("red_2_dense_penetration_and_3cycle.pdf", &rendered);
    verify(&scene, &rendered, 420, 280);
}

#[test]
fn crossing_lattice_enforces_the_requested_byte_budget() {
    let vp = (400.0, 400.0);
    let cam_eye = DVec3::new(0.0, -9.5, 4.5);
    let cam = CameraSpec::perspective(cam_eye, DVec3::ZERO, 38.0);

    let mut meshes = Vec::new();
    let palette = [[0.16, 0.30, 0.78], [0.88, 0.62, 0.18], [0.14, 0.68, 0.62], [0.78, 0.24, 0.42]];
    let n_tubes = 12usize;
    let n_steps = 80usize;
    let n_sides = 8usize;
    let mut total_tris = 0usize;

    for i in 0..n_tubes {
        let mut m = TriMesh3D::new();
        let mut cols = Vec::new();
        let angle = std::f64::consts::PI * (i as f64) / (n_tubes as f64);
        let dir = DVec3::new(angle.cos(), angle.sin(), 0.0);
        let perp = DVec3::new(-angle.sin(), angle.cos(), 0.0);
        let mut pts = Vec::with_capacity(n_steps);
        for s in 0..n_steps {
            let t = -3.0 + 6.0 * (s as f64) / ((n_steps - 1) as f64);
            let wave = 0.42 * (1.8 * t + i as f64 * 0.7).sin();
            let z = 0.28 * (2.4 * t + i as f64 * 1.1).cos();
            pts.push(dir * t + perp * wave + DVec3::Z * z);
        }
        append_curved_tube(&mut m, &mut cols, &pts, 0.13, n_sides, palette[i % palette.len()], cam_eye);
        m.vertex_colors = Some(cols);
        total_tris += m.indices.len();
        meshes.push(object(m));
    }
    let mut scene = view(cam, meshes);
    let mut rendered = scene.render_2d(vp).unwrap();
    rendered.background = Some(ColorRgba::rgb(0.08, 0.09, 0.12));
    dump_pdf_if_requested("red_3_budget_pressure.pdf", &rendered);
    verify(&scene, &rendered, 300, 300);
    scene.tuning.max_visibility_memory_bytes = 64 * 1024;
    let error = scene.render_2d(vp).unwrap_err();
    let mathdraw_core::RenderError::VisibilityBudgetExceeded {
        used_bytes,
        requested_bytes,
        budget_bytes,
        active_faces,
        ..
    } = error
    else {
        panic!("unexpected error: {error}")
    };
    assert_eq!(budget_bytes, 64 * 1024);
    assert_eq!(active_faces, total_tris);
    assert!(used_bytes <= budget_bytes && requested_bytes > budget_bytes - used_bytes);
}
