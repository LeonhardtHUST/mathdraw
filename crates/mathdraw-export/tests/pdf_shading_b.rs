//! Production PDF Type 4 readback and opaque coverage merging tests.
mod pdf;
use flate2::read::ZlibDecoder;
use glam::{DVec2, DVec3};
use mathdraw_core::scene::{ProjectedEdge2D, ProjectedMesh2D, ProjectedTri2D};
use mathdraw_core::{
    build_polyhedron, CameraSpec, ColorRgba, LightingSpec, MaterialSpec, MeshEdge, RenderedScene2D, Scene3D, SceneMesh,
    ShadingMode, StrokeStyle, TransparencyMode, TuningSpec,
};
use mathdraw_export::{write_vector_pdf_with_options, CoordBits, PdfExportOptions, PdfTextMode, ViewportPanel};
use pdf::{content, find_subslice, page_ops};
use std::io::Read;

struct DecodedShading {
    bits: u8,
    decode: [f64; 4],
    verts: Vec<(u64, u64, [u8; 3])>,
}

fn parse_number_after(haystack: &str, key: &str) -> Option<f64> {
    let idx = haystack.find(key)?;
    let rest = haystack[idx + key.len()..].trim_start();
    let token = rest.split_whitespace().next()?;
    token.parse::<f64>().ok()
}

fn parse_decode_xy(dict: &str) -> Option<[f64; 4]> {
    let idx = dict.find("/Decode")?;
    let rest = &dict[idx + "/Decode".len()..];
    let a = rest.find('[')?;
    let b = rest[a + 1..].find(']')?;
    let nums: Vec<f64> = rest[a + 1..a + 1 + b].split_whitespace().filter_map(|s| s.parse::<f64>().ok()).collect();
    if nums.len() >= 4 {
        Some([nums[0], nums[1], nums[2], nums[3]])
    } else {
        None
    }
}

fn read_be_uint(bytes: &[u8]) -> u64 {
    let mut v = 0u64;
    for &b in bytes {
        v = (v << 8) | (b as u64);
    }
    v
}

type Vertex = (u64, u64, [u8; 3]);

fn unpack_vertices(raw: &[u8], bits: u8) -> Vec<Vertex> {
    let cb = usize::from(bits) / 8;
    let rec = 4 + cb * 2;
    let mut out = Vec::new();
    assert_eq!(raw.len() % rec, 0);
    for vertex in raw.chunks_exact(rec) {
        match vertex[0] {
            0 => {}
            flag @ (1 | 2) => {
                let n = out.len();
                assert!(n >= 3 && n % 3 == 0);
                out.extend([out[n - 1 - usize::from(flag)], out[n - 1]]);
            }
            flag => panic!("unexpected mesh flag {flag}"),
        }
        let x = read_be_uint(&vertex[1..=cb]);
        let y = read_be_uint(&vertex[1 + cb..=2 * cb]);
        out.push((x, y, vertex[1 + 2 * cb..].try_into().unwrap()));
    }
    assert_eq!(out.len() % 3, 0);
    out
}

fn extract_type4_shadings(pdf: &[u8]) -> Vec<DecodedShading> {
    let mut out = Vec::new();
    let mut pos = 0usize;
    let marker = b"/ShadingType 4";
    while let Some(hit) = find_subslice(pdf, marker, pos) {
        let dict_start = pdf[..hit].iter().rposition(|&b| b == b'<').unwrap_or(hit);
        let stream_kw = find_subslice(pdf, b"stream", hit).expect("Type 4 stream keyword");
        let dict_str = String::from_utf8_lossy(&pdf[dict_start..stream_kw]);
        let bits = parse_number_after(&dict_str, "/BitsPerCoordinate").expect("BitsPerCoordinate") as u8;
        let decode = parse_decode_xy(&dict_str).expect("Decode array");
        assert!(dict_str.contains("/FlateDecode"));
        assert!(!dict_str.contains("/Predictor"), "one decompression row per vertex");
        let mut s_start = stream_kw + b"stream".len();
        if pdf.get(s_start) == Some(&b'\r') {
            s_start += 1;
        }
        if pdf.get(s_start) == Some(&b'\n') {
            s_start += 1;
        }
        // Compressed data can end in CR or LF. The stream dictionary,
        // not a text delimiter, defines the last byte of its checksum.
        let len = parse_number_after(&dict_str, "/Length").unwrap() as usize;
        let end_kw = s_start + len;
        let mut raw = Vec::new();
        ZlibDecoder::new(&pdf[s_start..end_kw]).read_to_end(&mut raw).expect("zlib decode Type 4");
        out.push(DecodedShading { bits, decode, verts: unpack_vertices(&raw, bits) });
        pos = end_kw;
    }
    out
}

fn reconstruct_xy(sh: &DecodedShading, qx: u64, qy: u64) -> (f64, f64) {
    let max_q = ((1u64 << (sh.bits as u32)) - 1) as f64;
    let x = sh.decode[0] + (qx as f64 / max_q) * (sh.decode[1] - sh.decode[0]);
    let y = sh.decode[2] + (qy as f64 / max_q) * (sh.decode[3] - sh.decode[2]);
    (x, y)
}

fn base_projected_mesh(tris: Vec<ProjectedTri2D>, shading: ShadingMode, alpha: f32) -> ProjectedMesh2D {
    let tri_mesh = build_polyhedron(
        &[DVec3::new(0.0, 0.0, 0.0), DVec3::new(1.0, 0.0, 0.0), DVec3::new(0.0, 1.0, 0.0)],
        &[vec![0, 1, 2]],
    )
    .unwrap();
    let material = MaterialSpec {
        base_color: ColorRgba::new(0.4, 0.5, 0.6, alpha),
        back_color: None,
        specular: 0.0,
        shininess: 16.0,
        crease_angle_deg: 30.0,
        cel_bands: None,
        mesh_edge: None,
        transparency: TransparencyMode::PerFacet,
        shading,
    };
    let scene = Scene3D {
        meshes: vec![SceneMesh { mesh: tri_mesh, material, silhouette_stroke: None, hidden_silhouette_stroke: None }],
        curves: Vec::new(),
        decals: Vec::new(),
        labels: Vec::new(),
        markers_3d: Vec::new(),
        overlays_2d: Vec::new(),
        lighting: LightingSpec::default(),
        camera: CameraSpec::orthographic(DVec3::Z * 5.0, DVec3::ZERO, 2.0),
        tuning: TuningSpec::default(),
    };
    let mut m = scene.render_2d((200.0, 200.0)).unwrap().meshes().last().unwrap().clone();
    m.front_tris = tris;
    m.back_tris.clear();
    m.front_clip_contours.clear();
    m.back_clip_contours.clear();
    m.front_mesh_edges.clear();
    m.back_mesh_edges.clear();
    m
}

fn make_scene(meshes: Vec<ProjectedMesh2D>, w: f64, h: f64) -> RenderedScene2D {
    RenderedScene2D::from_meshes((w, h), meshes, Default::default())
}

fn check_quad_readback(pts: [DVec2; 4], bits: CoordBits, corrupt_decode_dx: f64) -> Result<(f64, bool), String> {
    let c = [
        ColorRgba::rgb(0.85, 0.25, 0.20),
        ColorRgba::rgb(0.20, 0.75, 0.35),
        ColorRgba::rgb(0.15, 0.35, 0.85),
        ColorRgba::rgb(0.80, 0.70, 0.20),
    ];
    let t0 = ProjectedTri2D::from_display([pts[0], pts[1], pts[2]], [c[0], c[1], c[2]]);
    let t1 = ProjectedTri2D::from_display([pts[0], pts[2], pts[3]], [c[0], c[2], c[3]]);
    let scene = make_scene(vec![base_projected_mesh(vec![t0, t1], ShadingMode::Gouraud, 1.0)], 600.0, 600.0);
    let panels = [ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &scene }];
    let opts = PdfExportOptions { coord_bits: bits };
    let (pdf, _) =
        write_vector_pdf_with_options(600.0, 600.0, &panels, PdfTextMode::PdfOutlines, opts).expect("pdf export");
    let mut shadings = extract_type4_shadings(&pdf);
    assert_eq!(shadings.len(), 1, "expected 1 Type 4 shading");
    let sh = &mut shadings[0];
    assert_eq!(sh.bits, bits.bits());
    // The source facets come last, after their shared sampling domain.
    let (triangles, remainder) = sh.verts.as_chunks::<3>();
    assert!(remainder.is_empty());
    let mut facets = triangles.last_chunk::<2>().unwrap().to_vec();
    // Strip encoding can start each triangle at any of its three corners.
    // Identify every vertex by its distinct encoded colour.
    let rgb = c.map(|v| [v.r, v.g, v.b].map(|x| (255. * x).round() as u8));
    facets.sort_by_key(|t| !t.iter().any(|v| v.2 == rgb[1]));
    let mut vertices = Vec::new();
    for (tri, ids) in facets.iter().zip([[0, 1, 2], [0, 2, 3]]) {
        for k in ids {
            vertices.push(*tri.iter().find(|v| v.2 == rgb[k]).expect("corner colour"));
        }
    }
    sh.decode[1] += corrupt_decode_dx;
    let shared_ok = vertices[0] == vertices[3] && vertices[2] == vertices[4];

    let expected = [pts[0], pts[1], pts[2], pts[0], pts[2], pts[3]];
    let max_q = bits.max_quant() as f64;
    let tol_x = 0.5 * (sh.decode[1] - sh.decode[0]).abs() / max_q + 1e-9;
    let tol_y = 0.5 * (sh.decode[3] - sh.decode[2]).abs() / max_q + 1e-9;
    let mut max_err = 0.0_f64;
    for (v, e) in vertices.iter().zip(expected.iter()) {
        let (rx, ry) = reconstruct_xy(sh, v.0, v.1);
        let dx = (rx - e.x).abs();
        let dy = (ry - e.y).abs();
        max_err = max_err.max(dx).max(dy);
        if dx > tol_x || dy > tol_y {
            return Err(format!("drift dx={dx:.3e} (tol {tol_x:.3e}), dy={dy:.3e} (tol {tol_y:.3e})"));
        }
    }
    Ok((max_err, shared_ok))
}

#[test]
fn b1_production_pdf_readback_quantization_and_negative_control() {
    let cases = [
        (
            "normal",
            [DVec2::new(10.0, 20.0), DVec2::new(410.0, 20.0), DVec2::new(410.0, 320.0), DVec2::new(10.0, 320.0)],
        ),
        (
            "neg_zero_cross",
            [
                DVec2::new(-120.25, -40.75),
                DVec2::new(80.5, -40.75),
                DVec2::new(80.5, 95.125),
                DVec2::new(-120.25, 95.125),
            ],
        ),
        (
            "large_offset",
            [
                DVec2::new(10_000.1, 20_000.2),
                DVec2::new(10_500.3, 20_000.2),
                DVec2::new(10_500.3, 20_400.4),
                DVec2::new(10_000.1, 20_400.4),
            ],
        ),
        (
            "tiny_span",
            [
                DVec2::new(100.0, 100.0),
                DVec2::new(100.0004, 100.0),
                DVec2::new(100.0004, 100.0003),
                DVec2::new(100.0, 100.0003),
            ],
        ),
        (
            "half_step",
            [
                DVec2::new(0.0, 0.0),
                DVec2::new(499.9999847, 0.0),
                DVec2::new(499.9999847, 499.9999847),
                DVec2::new(0.0, 499.9999847),
            ],
        ),
        (
            "sliver",
            [DVec2::new(10.0, 10.0), DVec2::new(510.0, 10.0), DVec2::new(510.0, 10.02), DVec2::new(10.0, 10.02)],
        ),
    ];
    for bits in [CoordBits::Bits16, CoordBits::Bits24, CoordBits::Bits32] {
        for (name, pts) in cases {
            let (err, shared_ok) = check_quad_readback(pts, bits, 0.0)
                .unwrap_or_else(|e| panic!("case {name} bits={} failed: {e}", bits.bits()));
            assert!(shared_ok, "shared vertices must be bit-identical for {name}");
            if bits == CoordBits::Bits24 {
                assert!(err < 1e-4, "24-bit max error too large on {name}: {err}");
            }
        }
    }
    let neg = check_quad_readback(cases[4].1, CoordBits::Bits24, 0.001);
    assert!(neg.is_err(), "negative control with mismatched /Decode must fail");
}

#[test]
fn b0_b2_contiguous_opaque_merging_and_barrier_isolation() {
    let pts = [DVec2::new(50.0, 50.0), DVec2::new(350.0, 50.0), DVec2::new(350.0, 350.0), DVec2::new(50.0, 350.0)];
    let c = [
        ColorRgba::rgb(0.9, 0.2, 0.2),
        ColorRgba::rgb(0.2, 0.8, 0.3),
        ColorRgba::rgb(0.2, 0.3, 0.9),
        ColorRgba::rgb(0.8, 0.7, 0.2),
    ];
    let t0 = ProjectedTri2D::from_display([pts[0], pts[1], pts[2]], [c[0], c[1], c[2]]);
    let t1 = ProjectedTri2D::from_display([pts[0], pts[2], pts[3]], [c[0], c[2], c[3]]);

    let intact =
        make_scene(vec![base_projected_mesh(vec![t0.clone(), t1.clone()], ShadingMode::Gouraud, 1.0)], 400.0, 400.0);
    let split = make_scene(
        vec![
            base_projected_mesh(vec![t0.clone()], ShadingMode::Gouraud, 1.0),
            base_projected_mesh(vec![t1.clone()], ShadingMode::Gouraud, 1.0),
        ],
        400.0,
        400.0,
    );
    let opts = PdfExportOptions::default();
    let (pdf_intact, _) = write_vector_pdf_with_options(
        400.0,
        400.0,
        &[ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &intact }],
        PdfTextMode::PdfOutlines,
        opts,
    )
    .unwrap();
    let (pdf_split, _) = write_vector_pdf_with_options(
        400.0,
        400.0,
        &[ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &split }],
        PdfTextMode::PdfOutlines,
        opts,
    )
    .unwrap();
    let sh_intact = extract_type4_shadings(&pdf_intact);
    let sh_split = extract_type4_shadings(&pdf_split);
    assert_eq!(sh_intact.len(), 1, "intact quad should emit 1 Type 4 stream");
    assert_eq!(sh_split.len(), 1, "consecutive opaque batches must merge into 1 Type 4 stream");
    assert_eq!(sh_intact[0].bits, 24);
    assert_eq!(sh_split[0].bits, 24);

    let mut b0 = base_projected_mesh(vec![t0], ShadingMode::Gouraud, 1.0);
    b0.material.mesh_edge = Some(MeshEdge::TriangleEdges(StrokeStyle::solid(ColorRgba::rgb(0.0, 0.0, 0.0), 1.0)));
    b0.front_mesh_edges.push(ProjectedEdge2D {
        trace: Default::default(),
        source_face: 0,
        a: pts[0],
        b: pts[2],
        depth_key: [0.; 2],
    });
    let barrier = make_scene(vec![b0, base_projected_mesh(vec![t1], ShadingMode::Gouraud, 1.0)], 400.0, 400.0);
    let (pdf_barrier, _) = write_vector_pdf_with_options(
        400.0,
        400.0,
        &[ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &barrier }],
        PdfTextMode::PdfOutlines,
        opts,
    )
    .unwrap();
    assert_eq!(
        extract_type4_shadings(&pdf_barrier).len(),
        2,
        "intervening non-empty mesh edge must flush opaque run and emit 2 Type 4 streams"
    );
}

#[test]
fn stacking_a_background_preserves_opaque_runs_and_paint_barriers() {
    let color = ColorRgba::rgb(0.25, 0.5, 0.75);
    let p = DVec2::new;
    let [a, b, c, d] = [p(5., 5.), p(90., 5.), p(90., 90.), p(5., 90.)];
    let mesh = |points: [DVec2; 3]| {
        let rgb = points.map(|v| ColorRgba::rgb(v.x as f32 / 100., 0.5, 0.75));
        base_projected_mesh(vec![ProjectedTri2D::from_display(points, rgb)], ShadingMode::Gouraud, 1.)
    };
    let mut meshes = vec![mesh([a, b, c]), mesh([a, c, d])];
    let mut background = make_scene(Vec::new(), 100., 100.);
    background.set_background(ColorRgba::rgb(0.5, 0.5, 0.5));
    for n in [1, 2] {
        let drawing = make_scene(meshes.clone(), 100., 100.);
        let stack = mathdraw_export::stack_scenes(&[&background, &drawing]).unwrap();
        let mut reference = None;
        for scene in [&drawing, &stack] {
            let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene }];
            let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &panels, PdfTextMode::PdfOutlines).unwrap();
            let streams = extract_type4_shadings(&pdf);
            assert_eq!(streams.len(), n);
            let data: Vec<_> = streams.into_iter().map(|s| (s.decode, s.verts)).collect();
            if let Some(raw) = reference.take() {
                assert_eq!(data, raw);
            } else {
                reference = Some(data);
            }
        }
        let first = &mut meshes[0];
        first.material.mesh_edge = Some(MeshEdge::TriangleEdges(StrokeStyle::solid(color, 1.)));
        first.front_mesh_edges.push(ProjectedEdge2D {
            trace: Default::default(),
            source_face: 0,
            a,
            b: c,
            depth_key: [0.; 2],
        });
    }
}

fn write_pdf_file(path: &std::path::Path, scene: &RenderedScene2D, opts: PdfExportOptions) {
    let (w, h) = scene.viewport_pt;
    let panels = [ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene }];
    let (pdf, _) =
        write_vector_pdf_with_options(w as f32, h as f32, &panels, PdfTextMode::PdfOutlines, opts).expect("pdf export");
    std::fs::write(path, pdf).expect("write pdf");
}

fn make_disc_tris(cx: f64, cy: f64, r: f64, n: usize, col: ColorRgba) -> Vec<ProjectedTri2D> {
    let mut tris = Vec::with_capacity(n);
    for i in 0..n {
        let a0 = (i as f64) * std::f64::consts::TAU / (n as f64);
        let a1 = ((i + 1) as f64) * std::f64::consts::TAU / (n as f64);
        let p0 = DVec2::new(cx, cy);
        let p1 = DVec2::new(cx + r * a0.cos(), cy + r * a0.sin());
        let p2 = DVec2::new(cx + r * a1.cos(), cy + r * a1.sin());
        tris.push(ProjectedTri2D::from_display([p0, p1, p2], [ColorRgba { r: col.r + 0.05, ..col }, col, col]));
    }
    tris
}

#[test]
fn b0_b1_b2_dump_audit_pdfs_when_requested() {
    let Ok(dir) = std::env::var("MATHDRAW_STAGE_B_OUT") else { return };
    let out = std::path::PathBuf::from(dir);
    std::fs::create_dir_all(&out).unwrap();
    let pts = [DVec2::new(40.0, 40.0), DVec2::new(260.0, 40.0), DVec2::new(260.0, 260.0), DVec2::new(40.0, 260.0)];
    let c = [
        ColorRgba::rgb(0.85, 0.20, 0.18),
        ColorRgba::rgb(0.18, 0.65, 0.28),
        ColorRgba::rgb(0.16, 0.30, 0.82),
        ColorRgba::rgb(0.82, 0.68, 0.16),
    ];
    let t0 = ProjectedTri2D::from_display([pts[0], pts[1], pts[2]], [c[0], c[1], c[2]]);
    let t1 = ProjectedTri2D::from_display([pts[0], pts[2], pts[3]], [c[0], c[2], c[3]]);
    let opts = PdfExportOptions::default();

    for (bg_name, bg) in [("white", ColorRgba::rgb(1.0, 1.0, 1.0)), ("black", ColorRgba::rgb(0.0, 0.0, 0.0))] {
        let mut intact = make_scene(
            vec![base_projected_mesh(vec![t0.clone(), t1.clone()], ShadingMode::Gouraud, 1.0)],
            300.0,
            300.0,
        );
        intact.set_background(bg);
        write_pdf_file(&out.join(format!("quad_intact_{bg_name}.pdf")), &intact, opts);

        let mut split = make_scene(
            vec![
                base_projected_mesh(vec![t0.clone()], ShadingMode::Gouraud, 1.0),
                base_projected_mesh(vec![t1.clone()], ShadingMode::Gouraud, 1.0),
            ],
            300.0,
            300.0,
        );
        split.set_background(bg);
        write_pdf_file(&out.join(format!("quad_split_{bg_name}.pdf")), &split, opts);
    }

    // Type 4 overlap order verification (A then B vs B then A).
    let red = ColorRgba::rgb(0.90, 0.12, 0.12);
    let blue = ColorRgba::rgb(0.12, 0.25, 0.90);
    let ta = ProjectedTri2D::from_display(
        [DVec2::new(40.0, 60.0), DVec2::new(240.0, 60.0), DVec2::new(140.0, 240.0)],
        [red, red, ColorRgba::rgb(0.85, 0.12, 0.12)],
    );
    let tb = ProjectedTri2D::from_display(
        [DVec2::new(60.0, 220.0), DVec2::new(260.0, 220.0), DVec2::new(160.0, 40.0)],
        [blue, blue, ColorRgba::rgb(0.12, 0.25, 0.85)],
    );
    let mut ab =
        make_scene(vec![base_projected_mesh(vec![ta.clone(), tb.clone()], ShadingMode::Gouraud, 1.0)], 300.0, 300.0);
    ab.set_background(ColorRgba::rgb(1.0, 1.0, 1.0));
    write_pdf_file(&out.join("overlap_ab.pdf"), &ab, opts);
    let mut ba = make_scene(vec![base_projected_mesh(vec![tb, ta], ShadingMode::Gouraud, 1.0)], 300.0, 300.0);
    ba.set_background(ColorRgba::rgb(1.0, 1.0, 1.0));
    write_pdf_file(&out.join("overlap_ba.pdf"), &ba, opts);

    // Unstroked circle at each supported coordinate precision.
    let disc = make_disc_tris(150.0, 150.0, 100.0, 64, ColorRgba::rgb(0.15, 0.35, 0.70));
    let mut disc_scene = make_scene(vec![base_projected_mesh(disc, ShadingMode::Gouraud, 1.0)], 300.0, 300.0);
    disc_scene.set_background(ColorRgba::rgb(1.0, 1.0, 1.0));
    write_pdf_file(&out.join("disc_clipped.pdf"), &disc_scene, PdfExportOptions { coord_bits: CoordBits::Bits24 });
    write_pdf_file(&out.join("disc_bits16.pdf"), &disc_scene, PdfExportOptions { coord_bits: CoordBits::Bits16 });
    write_pdf_file(&out.join("disc_bits32.pdf"), &disc_scene, PdfExportOptions { coord_bits: CoordBits::Bits32 });
}

// Inspect paints in execution order, including the layer's local clips.
fn paint_ops(pdf: &[u8]) -> String {
    let mut result = String::new();
    for line in page_ops(pdf).lines() {
        if let Some(name) = line.strip_suffix(" Do") {
            result.push_str(&content(pdf, name));
        } else {
            result.push_str(line);
        }
        result.push('\n');
    }
    result
}

#[test]
fn a_shared_silhouette_is_applied_to_one_call_per_layer() {
    for alpha in [1., 0.5] {
        let mut tris = make_disc_tris(50., 50., 45., 12, ColorRgba::rgb(0., 0., 0.));
        for (i, tri) in tris.iter_mut().enumerate() {
            tri.vertex_colors = [0.1, 0.5, 0.9].map(|r| ColorRgba::new(r, i as f32 / 12., 0.2, alpha));
        }
        let scene = make_scene(vec![base_projected_mesh(tris, ShadingMode::Gouraud, alpha)], 100., 100.);
        let panel = ViewportPanel { offset_x_pt: 12., offset_y_pt: 8., scene: &scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(130., 120., &[panel], PdfTextMode::PdfOutlines).unwrap();
        let page = page_ops(&pdf);
        let (outer, body) = page.split_once("W*\nn\n").expect("missing layer silhouette");
        assert_eq!(outer.matches(" l\n").count(), 11);
        assert_eq!(body.matches(" Do").count(), 1, "the silhouette should clip just one form");
        assert!(!body.contains(" sh"));
        let inner = content(&pdf, "/XO0");
        assert_eq!(inner.matches(" sh").count(), 12);
        assert_eq!(inner.matches("W*\nn\n").count(), 11);
        assert_eq!(String::from_utf8_lossy(&pdf).matches("/S /Transparency").count(), usize::from(alpha < 1.));
    }
}

#[test]
fn the_surface_replaces_the_domain_face_with_the_same_corners() {
    let p = [DVec2::new(20., 10.), DVec2::new(60., 10.), DVec2::new(40., 30.)];
    let colors = [0.2, 0.6, 0.8].map(|r| ColorRgba::rgb(r, 0.4, 0.2));
    let tri = ProjectedTri2D::from_display(p, colors);
    let scene = make_scene(vec![base_projected_mesh(vec![tri], ShadingMode::Gouraud, 1.)], 100., 100.);
    let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
    for bits in [CoordBits::Bits16, CoordBits::Bits24, CoordBits::Bits32] {
        let opts = PdfExportOptions { coord_bits: bits };
        let (pdf, _) =
            write_vector_pdf_with_options(100., 100., std::slice::from_ref(&panel), PdfTextMode::PdfOutlines, opts)
                .unwrap();
        let shadings = extract_type4_shadings(&pdf);
        assert_eq!(shadings.len(), 1);
        let mesh = &shadings[0];
        let (surface, fill) = mesh.verts.as_chunks::<3>().0.split_last().unwrap();
        assert_eq!(fill.len(), 7, "the full window and its one real face must occur once");
        for (q, c) in p.into_iter().zip(colors) {
            let matches = |&(x, y, rgb): &Vertex| {
                let (a, b) = reconstruct_xy(mesh, x, y);
                DVec2::new(a, b).distance(q) < 0.002 && rgb == c.rgb8()
            };
            assert!(surface.iter().any(matches), "missing surface vertex at {q}");
        }
        let points = |tri: &[Vertex; 3]| {
            let mut xy = tri.map(|(x, y, _)| (x, y));
            xy.sort_unstable();
            xy
        };
        assert!(!fill.iter().any(|f| points(f) == points(surface)), "the same triangle was shaded twice at {bits:?}");
    }
}

#[test]
fn an_empty_quantized_clip_has_no_shading_resource() {
    let p = DVec2::new;
    let colors = [0.1, 0.8, 0.4].map(|r| ColorRgba::rgb(r, 0.4, 0.2));
    let ground = ProjectedTri2D::from_display([p(0., 0.), p(100., 0.), p(0., 100.)], colors);
    for (width, count) in [(0.0001, 1), (0.001, 2)] {
        let stripe = ProjectedTri2D::from_display([p(5., 5.), p(5. + width, 5.), p(5., 25.)], colors);
        let mesh = base_projected_mesh(vec![ground.clone(), stripe], ShadingMode::Gouraud, 1.);
        let scene = make_scene(vec![mesh], 100., 100.);
        let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
        assert_eq!(extract_type4_shadings(&pdf).len(), count, "stripe width {width}");
        assert_eq!(paint_ops(&pdf).matches(" sh").count(), count);
    }
}

#[test]
fn occluding_front_faces_have_a_separate_antialiased_clip() {
    let back = ColorRgba::rgb(0.2, 0.3, 0.9);
    let near = ColorRgba::rgb(0.9, 0.1, 0.2);
    let plane = |x, y| DVec2::new(x, y);
    let points = [plane(0., 0.), plane(180., 0.), plane(180., 180.), plane(0., 180.)];
    let base = [
        ProjectedTri2D::from_display([points[0], points[1], points[2]], [ColorRgba::rgb(0.2, 0.4, 0.9), back, back]),
        ProjectedTri2D::from_display([points[0], points[2], points[3]], [ColorRgba::rgb(0.2, 0.4, 0.9), back, back]),
    ];
    let corners = [plane(25., 37.), plane(158., 45.), plane(90., 135.)];
    let lip = ProjectedTri2D::from_display(corners, [ColorRgba::rgb(0.9, 0.2, 0.2), near, near]);
    let sheet = |tris| base_projected_mesh(tris, ShadingMode::Gouraud, 1.0);
    // A fold within one front-facing sheet and two overlapping objects have the same coverage.
    for meshes in
        [vec![sheet([base.to_vec(), vec![lip.clone()]].concat())], vec![sheet(base.to_vec()), sheet(vec![lip])]]
    {
        let scene = make_scene(meshes, 200., 200.);
        let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(200., 200., &[panel], PdfTextMode::PdfOutlines).unwrap();
        let ops = paint_ops(&pdf);
        assert_eq!(ops.matches("W*\nn\n").count(), 2, "one outer clip and one internal boundary: {ops}");
        let (background, foreground) = ops.split_once("/SH0 sh").unwrap();
        let grid = mathdraw_core::ScreenTolerancePt::PDF_PATH_GRID_PER_PT as i64;
        let point = |x: i64, y: i64| format!("{} {} ", x * grid, y * grid);
        assert!(background.contains(&point(180, 180)));
        for (x, y) in [(25, 37), (158, 45), (90, 135)] {
            assert!(foreground.contains(&point(x, y)));
        }
        let meshes = extract_type4_shadings(&pdf);
        assert_eq!(meshes.len(), 2);
        assert!(meshes[0].verts.iter().all(|v| v.2[2] > v.2[0]));
        assert!(meshes[1].verts.iter().all(|v| v.2[0] > v.2[2]));
        // A low-resolution pixel may cover a tip while its sampling
        // point lies well outside the source triangle. Check the actual
        // decoded field, independent of the support triangulation.
        let lip = &meshes[1];
        let xy = |&(x, y, _): &Vertex| DVec2::from(reconstruct_xy(lip, x, y));
        let triangles = lip.verts.as_chunks::<3>().0;
        for tip in corners {
            assert!(triangles.last().unwrap().iter().any(|v| xy(v).distance(tip) < 0.001));
            for direction in [DVec2::X, DVec2::Y, -DVec2::X, -DVec2::Y] {
                let q = tip + 3.9 * direction;
                let inside = |t: &[Vertex; 3]| {
                    let [a, b, c] = t.each_ref().map(xy);
                    let side = [(a, b), (b, c), (c, a)].map(|(s, e)| (e - s).perp_dot(q - s));
                    side.iter().all(|&v| v >= 0.) || side.iter().all(|&v| v <= 0.)
                };
                assert!(triangles.iter().any(inside), "missing sample at {q}");
            }
        }
        assert_eq!(ops.matches("/SH0 sh").count(), 1);
        assert_eq!(ops.matches("/SH1 sh").count(), 1);
        assert!(foreground.contains("/SH1 sh"));
    }
}

#[test]
fn creases_split_even_without_area_overlap_in_meshes_and_raw_overlays() {
    use mathdraw_core::{Overlay2DLayer, OverlayNode};
    let p = DVec2::new;
    let cap = ColorRgba::rgb(0.2, 0.1, 0.1);
    let wall = ColorRgba::rgb(0.9, 0.45, 0.3);
    let edge = [p(18., 11.), p(88., 43.)];
    // The two orientations exercise both winding conventions in a raw overlay.
    let tris = vec![
        ProjectedTri2D::from_display([edge[0], edge[1], p(60., 4.)], [cap, cap, ColorRgba::rgb(0.4, 0.1, 0.1)]),
        ProjectedTri2D::from_display([edge[0], edge[1], p(13., 92.)], [wall, wall, ColorRgba::rgb(0.95, 0.45, 0.3)]),
    ];
    let mesh = make_scene(vec![base_projected_mesh(tris.clone(), ShadingMode::Gouraud, 1.)], 100., 100.);
    let mut overlay = make_scene(vec![], 100., 100.);
    overlay.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(tris)]));
    for scene in [&mesh, &overlay] {
        let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
        let ops = paint_ops(&pdf);
        assert_eq!(ops.matches("W*\nn\n").count(), 2, "missing cap or wall clip");
        let data = extract_type4_shadings(&pdf);
        assert_eq!(data.len(), 2);
        let mut sides = [false; 2];
        for mesh in data {
            let wall = mesh.verts[0].2[0] > 200;
            sides[usize::from(wall)] = true;
            assert!(mesh.verts.iter().all(|v| (v.2[0] > 200) == wall), "edge colours crossed a crease");
            for (x, y, _) in &mesh.verts {
                let (a, b) = reconstruct_xy(&mesh, *x, *y);
                assert!((0.0..=100.).contains(&a) && (0.0..=100.).contains(&b), "off-page vertex {a}, {b}");
            }
        }
        assert!(sides.into_iter().all(|v| v));
    }
}

#[test]
fn partial_shared_edge_compares_both_interpolated_endpoint_colours() {
    let p = DVec2::new;
    let grey = |v| ColorRgba::rgb(v, v, v);
    let top = ProjectedTri2D::from_display([p(10., 35.), p(90., 35.), p(50., 80.)], [grey(0.), grey(1.), grey(0.5)]);
    // The visible edge meets the middle half of a longer edge. Both colour
    // fields agree at the midpoint, even when they run in opposite directions.
    for (a, b, clips) in [(0.25, 0.75, 1), (0.75, 0.25, 2)] {
        let bottom =
            ProjectedTri2D::from_display([p(30., 35.), p(70., 35.), p(50., 10.)], [grey(a), grey(b), grey(0.5)]);
        let mesh = base_projected_mesh(vec![top.clone(), bottom], ShadingMode::Gouraud, 1.);
        let scene = make_scene(vec![mesh], 100., 100.);
        let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
        assert_eq!(paint_ops(&pdf).matches("W*\nn\n").count(), clips, "endpoint colours {a} and {b}");
    }
}

#[test]
fn a_colour_fan_never_replays_the_other_sectors() {
    // Touching wedges of different gradients all need a separate clip. The
    // amount read by a PDF painter must be linear in the number of wedges.
    for count in [8, 32] {
        let mut tris = make_disc_tris(50., 50., 45., count, ColorRgba::rgb(0., 0., 0.));
        for (i, tri) in tris.iter_mut().enumerate() {
            let c = ColorRgba::rgb(i as f32 / count as f32, 0.1, 0.2);
            tri.vertex_colors = [c, ColorRgba::rgb(1., 0., 0.), ColorRgba::rgb(0., 0., 1.)];
        }
        let mesh = base_projected_mesh(tris, ShadingMode::Gouraud, 1.);
        let scene = make_scene(vec![mesh], 100., 100.);
        let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
        let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
        let ops = paint_ops(&pdf);
        let meshes = extract_type4_shadings(&pdf);
        let mut reads = vec![0; meshes.len()];
        for line in ops.lines().filter(|line| line.ends_with(" sh")) {
            let id: usize = line.strip_prefix("/SH").unwrap().strip_suffix(" sh").unwrap().parse().unwrap();
            reads[id] += 1;
        }
        let visits: usize = meshes.iter().zip(&reads).map(|(m, n)| m.verts.len() / 3 * n).sum();
        assert_eq!(ops.matches("W*\nn\n").count(), count);
        assert_eq!(meshes.len(), count);
        // The three corners plus four domain corners give eight triangles
        // by Euler's formula. Each constrained side adds at most two.
        let per_sector = 1 + 8 + 2 * 3;
        assert!(visits <= per_sector * count, "{count} facets required {visits} triangle visits");
        assert!(reads.iter().all(|&n| n == 1), "{reads:?}");
    }
}

#[test]
fn a_small_transparent_patch_does_not_allocate_a_full_page_group() {
    let p = DVec2::new;
    let tri = ProjectedTri2D::from_display(
        [p(30., 40.), p(40., 42.), p(34., 52.)],
        [0.2, 0.4, 0.6].map(|r| ColorRgba::new(r, 0.3, 0.5, 0.5)),
    );
    let scene = make_scene(vec![base_projected_mesh(vec![tri], ShadingMode::Gouraud, 0.5)], 2000., 2000.);
    let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
    let (pdf, _) = mathdraw_export::write_vector_pdf(2000., 2000., &[panel], PdfTextMode::PdfOutlines).unwrap();
    let data = String::from_utf8_lossy(&pdf);
    assert_eq!(data.matches("/S /Transparency").count(), 1);
    let rect: Vec<f32> = data
        .split_once("/BBox [")
        .unwrap()
        .1
        .split(']')
        .next()
        .unwrap()
        .split_whitespace()
        .map(|s| s.parse().unwrap())
        .collect();
    assert!(rect[0] <= 30. && rect[1] <= 40. && rect[2] >= 40. && rect[3] >= 52.);
    assert!(rect[2] - rect[0] < 15. && rect[3] - rect[1] < 17., "{rect:?}");
}

#[test]
fn a_constant_field_keeps_the_outline_without_encoding_an_invisible_mesh() {
    let rgb = ColorRgba::rgb(1., 0., 0.);
    let points = [DVec2::new(10., 10.), DVec2::new(90., 40.), DVec2::new(20., 80.)];
    let tri = ProjectedTri2D::from_display(points, [rgb; 3]);
    let scene = make_scene(vec![base_projected_mesh(vec![tri], ShadingMode::Gouraud, 1.)], 100., 100.);
    let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
    let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
    let ops = paint_ops(&pdf);
    assert!(extract_type4_shadings(&pdf).is_empty());
    assert_eq!(ops.matches("1 0 0 rg").count(), 1);
    assert_eq!(ops.matches("f*").count(), 1);
    let grid = mathdraw_core::ScreenTolerancePt::PDF_PATH_GRID_PER_PT;
    for p in points {
        assert!(ops.contains(&format!("{} {} ", p.x * grid, p.y * grid)), "missing {p:?}: {ops}");
    }
}

#[test]
fn closely_spaced_solid_islands_keep_their_gaps_in_one_fill() {
    let p = DVec2::new;
    let c = ColorRgba::rgb(1., 0., 0.);
    let mut tris = vec![ProjectedTri2D::from_display(
        [p(0., 0.), p(100., 0.), p(0., 100.)],
        [0., 0.5, 1.].map(|v| ColorRgba::rgb(0., v, 1.)),
    )];
    // Each gap belongs to a visible part of the earlier gradient. Even
    // islands closer than a support width must leave that colour intact.
    let count = 32;
    for i in 0..count {
        let x = 10. + i as f64 * 0.25;
        tris.push(ProjectedTri2D::from_display([p(x, 20.), p(x + 0.125, 20.), p(x, 20.125)], [c; 3]));
    }
    let scene = make_scene(vec![base_projected_mesh(tris, ShadingMode::Gouraud, 1.)], 100., 100.);
    let panel = ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene };
    let (pdf, _) = mathdraw_export::write_vector_pdf(100., 100., &[panel], PdfTextMode::PdfOutlines).unwrap();
    let ops = paint_ops(&pdf);
    let rings: Vec<_> = ops
        .split("1 0 0 rg\n")
        .skip(1)
        .map(|s| s.split('\n').take_while(|l| *l != "Q").filter(|l| l.ends_with(" m")).count())
        .collect();
    assert_eq!(rings, [count]);
    assert_eq!(ops.matches(" sh\n").count(), 1);
    assert!(!ops.contains("B*"));
    let (base, fill) = ops.split_once("1 0 0 rg\n").unwrap();
    assert!(base.contains("/SH0 sh"));
    let unit = mathdraw_core::ScreenTolerancePt::PDF_PATH_GRID_PER_PT;
    for i in 0..count {
        let left = (10. + i as f64 * 0.25) * unit;
        for (x, y) in [(left, 20.), (left + 0.125 * unit, 20.), (left, 20.125)] {
            assert!(fill.contains(&format!("{} {} ", x, y * unit)), "missing corner {x} {y}");
        }
    }
}
