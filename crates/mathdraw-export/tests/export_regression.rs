mod pdf;
use glam::DVec3 as P;
use mathdraw_core::*;
use mathdraw_export::{write_vector_pdf, write_vector_svg, ViewportPanel};
use pdf::{content, page_ops};

fn check_sphere_opacity(ops: &str, coverings: usize) {
    let half = format!("/GS{0}_{0} gs", 0.5_f32.to_bits());
    let mut states = Vec::new();
    let mut half_alpha = false;
    let mut draws = Vec::new();
    for cmd in ops.lines() {
        match cmd {
            "q" => states.push(half_alpha),
            "Q" => half_alpha = states.pop().unwrap(),
            _ if cmd.ends_with(" gs") => half_alpha = cmd == half,
            _ if cmd.ends_with(" Do") => {
                assert!(half_alpha, "sphere covering painted with wrong opacity: {ops}");
                draws.push(cmd);
            }
            _ => assert!(!cmd.ends_with(" sh"), "unisolated shading: {ops}"),
        }
    }
    let expected: Vec<_> = (0..coverings).map(|k| format!("/XO{k} Do")).collect();
    assert_eq!(draws, expected, "{ops}");
}

#[test]
fn stacking_one_panel_preserves_native_shading_and_the_single_border() {
    let mut scene = test_sphere_scene();
    scene.meshes[0].material.base_color.a = 1.;
    scene.tuning.panel_border_width_pt = 1.;
    let panel = scene.render_2d((200., 200.)).unwrap();
    let svg = |scene: &RenderedScene2D| {
        write_vector_svg(200., 200., &[ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene }], Default::default())
            .unwrap()
    };
    let direct = svg(&panel);
    let stacked = svg(&mathdraw_export::stack_scenes(&[&panel]).unwrap());
    assert_eq!(stacked.matches("stroke-width=").count(), direct.matches("stroke-width=").count());
    assert_eq!(stacked.len(), direct.len());
    assert!(stacked == direct);
}

fn test_sphere_scene() -> Scene3D {
    let mesh = TriMesh3D::sphere(SphereSpec { center: P::ZERO, radius: 1.0, u_segs: 12, v_segs: 8 });
    let material = MaterialSpec {
        base_color: ColorRgba::new(1.0, 0.0, 0.0, 0.5),
        back_color: None,
        specular: 0.0,
        shininess: 24.0,
        crease_angle_deg: 32.0,
        cel_bands: None,
        mesh_edge: None,
        transparency: TransparencyMode::PerFacet,
        shading: ShadingMode::Faceted,
    };
    Scene3D {
        meshes: vec![SceneMesh { mesh, material, silhouette_stroke: None, hidden_silhouette_stroke: None }],
        curves: vec![],
        decals: vec![],
        labels: vec![],
        markers_3d: vec![],
        overlays_2d: vec![],
        lighting: LightingSpec::default(),
        camera: CameraSpec::orthographic(P::Z * 5.0, P::ZERO, 2.0),
        tuning: TuningSpec::default(),
    }
}

#[test]
fn translucent_sphere_keeps_both_coverings_in_direct_and_stacked_pdf() {
    let mut scene = test_sphere_scene();
    for shading in [ShadingMode::Faceted, ShadingMode::Gouraud] {
        scene.meshes[0].material.shading = shading;
        let panel = scene.render_2d((200., 200.)).unwrap();
        let transformed = mathdraw_export::stack_scenes(&[&panel]).unwrap();
        for scene in [&panel, &transformed] {
            let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene }];
            let (bytes, _) = write_vector_pdf(200., 200., &ps, mathdraw_export::PdfTextMode::PdfOutlines).unwrap();
            let data = String::from_utf8_lossy(&bytes);
            // Each side contributes its opacity once, even when a side has multiple colour regions.
            assert_eq!(data.matches("/S /Transparency").count(), 2);
            assert_eq!(data.matches("/I true").count(), 2);
            check_sphere_opacity(&page_ops(&bytes), 2);
            let count = data.matches("/ShadingType 4").count();
            // Each flat face is exactly expressible by its path. Only the
            // interpolated sphere requires shading resources.
            let expected = if shading == ShadingMode::Gouraud { 2 } else { 0 };
            assert_eq!(count, expected, "{shading:?}");
        }
    }
}

#[test]
fn whole_object_group_and_svg_mesh_edge_distinct() {
    let mut scene = test_sphere_scene();
    let render = |s: &Scene3D| {
        let panel = s.render_2d((200.0, 200.0)).unwrap();
        let ps = [ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &panel }];
        (
            write_vector_svg(200.0, 200.0, &ps, Default::default()).expect("SVG export"),
            write_vector_pdf(200.0, 200.0, &ps, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0,
        )
    };

    let (svg_pf, pdf_pf) = render(&scene);
    scene.meshes[0].material.transparency = TransparencyMode::WholeObjectGroup;
    let (svg_wo, pdf_wo) = render(&scene);
    assert_ne!(svg_pf, svg_wo, "WholeObjectGroup must differ from PerFacet in SVG");
    assert_ne!(pdf_pf, pdf_wo, "WholeObjectGroup must differ from PerFacet in PDF");

    scene.meshes[0].material.mesh_edge =
        Some(mathdraw_core::MeshEdge::TriangleEdges(StrokeStyle::solid(ColorRgba::rgb(0.0, 1.0, 0.0), 1.0)));
    let (svg_edge, pdf_edge) = render(&scene);
    assert_ne!(svg_wo, svg_edge, "mesh_edge toggle must affect SVG output");
    assert_ne!(pdf_wo, pdf_edge, "mesh_edge toggle must affect PDF output");
}

const VP: (f64, f64) = (200., 200.);
fn crossing(alpha: f32) -> Scene3D {
    let mut s = test_sphere_scene();
    let sheet = |k: f64| {
        build_polyhedron(
            &[P::new(-1., -1., -k), P::new(1., -1., k), P::new(1., 1., k), P::new(-1., 1., -k)],
            &[vec![0, 1, 2, 3]],
        )
        .unwrap()
    };
    s.lighting.ambient = 1.;
    s.lighting.diffuse = 0.;
    s.meshes[0].mesh = sheet(0.5);
    let mut blue = s.meshes[0].clone();
    blue.material.base_color = ColorRgba::rgb(0., 0., 1.);
    blue.mesh = sheet(-0.5);
    s.meshes.push(blue);

    for m in &mut s.meshes {
        m.material.base_color.a = alpha;
    }
    s
}

#[test]
fn a_straight_silhouette_keeps_line_commands_but_a_sphere_keeps_cubics() {
    let commands = |mut scene: Scene3D| {
        scene.meshes.truncate(1);
        scene.meshes[0].material.base_color.a = 1.;
        scene.meshes[0].silhouette_stroke = Some(StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 0.7));
        let panel = scene.render_2d(VP).unwrap();
        assert!(panel.outlines().any(|o| !o.paths.is_empty()));
        let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let (pdf, _) =
            write_vector_pdf(VP.0 as f32, VP.1 as f32, &ps, mathdraw_export::PdfTextMode::PdfOutlines).unwrap();
        page_ops(&pdf)
    };
    let sheet = commands(crossing(1.));
    let stroke = sheet.rsplit_once(" RG\n").unwrap().1;
    assert!(!stroke.contains(" c\n"), "a straight crease was expanded to a cubic");
    assert!(stroke.matches(" l\n").count() >= 4, "missing perimeter: {stroke}");
    let mut sphere = test_sphere_scene();
    sphere.meshes[0].material.shading = ShadingMode::Gouraud;
    sphere.meshes[0].mesh = TriMesh3D::sphere(SphereSpec { center: P::ZERO, radius: 1., u_segs: 48, v_segs: 24 });
    sphere.camera = CameraSpec::perspective(P::new(3., 4., 5.), P::ZERO, 35.);
    assert!(commands(sphere).contains(" c\n"));
}

fn colors_at(panel: &RenderedScene2D, x: f64) -> Vec<ColorRgba> {
    let q = glam::DVec2::new(x, 100.);
    panel
        .meshes()
        .flat_map(|m| &m.front_tris)
        .filter(|tri| {
            let p = tri.p;
            let signs = [0, 1, 2].map(|i| (p[i] - q).perp_dot(p[(i + 1) % 3] - q));
            signs.iter().all(|d| *d >= 0.) || signs.iter().all(|d| *d <= 0.)
        })
        .map(|t| t.color)
        .collect()
}

#[test]
fn crossing_visibility_is_local_and_independent_of_input_order() {
    for alpha in [1., 0.5] {
        let mut s = crossing(alpha);
        for _ in 0..2 {
            let panel = s.render_2d(VP).unwrap();
            let left = colors_at(&panel, 75.);
            let right = colors_at(&panel, 125.);
            assert!(left.last().unwrap().b > 0.99 && right.last().unwrap().r > 0.99);
            if alpha < 1. {
                assert!(left[0].r > 0.99 && right[0].b > 0.99);
            }
            s.meshes.reverse();
        }
    }
}

#[test]
fn gouraud_opacity_is_applied_once_per_visible_group() {
    let mut s = test_sphere_scene();
    s.meshes[0].material.shading = ShadingMode::Gouraud;
    for mode in [TransparencyMode::WholeObjectGroup, TransparencyMode::PerSheetGroup] {
        s.meshes[0].material.transparency = mode;
        let panel = s.render_2d(VP).unwrap();
        let pdf = write_vector_pdf(
            200.,
            200.,
            &[ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }],
            mathdraw_export::PdfTextMode::PdfOutlines,
        )
        .expect("PDF export")
        .0;
        // On a closed sphere the back is entirely covered within a whole-object
        // group. Independent sheets both contribute their colour and opacity.
        let expected = if mode == TransparencyMode::WholeObjectGroup { 1 } else { 2 };
        let data = String::from_utf8_lossy(&pdf);
        assert_eq!(data.matches("/ShadingType 4").count(), expected, "{mode:?}");
        assert_eq!(data.matches("/S /Transparency").count(), expected);
        assert_eq!(data.matches("/I true").count(), expected);
        check_sphere_opacity(&page_ops(&pdf), expected);
        let front = panel.meshes().map(|m| m.front_tris.len()).sum::<usize>();
        let back = panel.meshes().map(|m| m.back_tris.len()).sum::<usize>();
        assert!(front > 0);
        assert_eq!(back > 0, mode == TransparencyMode::PerSheetGroup);
    }
}

#[test]
fn raster_keeps_alpha_in_both_exports() {
    use glam::DVec2 as V;
    let mut s = test_sphere_scene();
    s.meshes.clear();
    s.decals.push(
        Decal::from(WrappedAsset3D::Raster(WrappedRaster3D {
            surface_id: None,
            vertices_3d: vec![P::ZERO, P::X, P::X + P::Y, P::Y],
            normals_3d: vec![P::Z; 4],
            uv_norm: vec![V::ZERO, V::X, V::ONE, V::Y],
            triangles: vec![[0, 1, 2], [0, 2, 3]],
            image: RasterImage2D { width: 1, height: 1, rgba: vec![200, 20, 0, 128], interpolate: true },
        }))
        .into(),
    );
    let mut panel = s.render_2d(VP).unwrap();
    let items = &mut panel.layers[0].paint;
    let layer = items.pop().unwrap();
    items.push(Paint::group(0.25, PaintGroup::new(vec![layer.clone(), layer])));
    assert!(panel.rasters().next().unwrap().alpha.contains(&128));
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
    let pdf = write_vector_pdf(200., 200., &panels, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
    assert!(String::from_utf8_lossy(&pdf).contains("/SMask"));
    let svg = write_vector_svg(200., 200., &panels, Default::default()).expect("SVG export");
    assert_eq!(svg.matches("image/png").count(), 1);
    println!("shared image, two masks: PDF {} bytes, SVG {} bytes", pdf.len(), svg.len());
    assert!(svg.contains(r#"<g opacity="0.25">"#));
    let txt = String::from_utf8_lossy(&pdf);
    assert!(txt.contains("/ca 0.25"));
    // The image belongs to the isolated group, which draws it twice. The
    // page only needs the form, not a duplicate entry for its child.
    assert_eq!(txt.matches("/IM0 ").count(), 1);
    let inner = content(&pdf, "/XO0");
    assert_eq!(inner.matches("/IM0 Do").count(), 2);
    assert_eq!(page_ops(&pdf).matches("/XO0 Do").count(), 1);
    assert_eq!(txt.matches("/Subtype /Image").count(), 2);
}

#[test]
fn partial_near_and_far_faces_are_retriangulated() {
    let mut s = test_sphere_scene();
    s.camera = CameraSpec::perspective_with_clip(P::ZERO, -P::Z, 90., 1., 10.);
    for z in [-0.5, -11.] {
        s.meshes[0].mesh =
            build_polyhedron(&[P::new(-1., -1., -2.), P::new(1., -1., -2.), P::new(0., 1., z)], &[vec![0, 1, 2]])
                .unwrap();
        let panel = s.render_2d(VP).unwrap();
        let m = &panel.meshes().next().unwrap();
        assert_eq!(m.front_tris.len() + m.back_tris.len(), 2);
    }
}
#[test]
fn independent_sphere_occludes_decal_interior() {
    let mut s = test_sphere_scene();
    let host = TriMesh3D::sphere(SphereSpec { center: P::ZERO, radius: 1., u_segs: 16, v_segs: 8 })
        .primary_chart()
        .unwrap()
        .clone();
    let poly = Polygon2D::simple(vec![glam::DVec2::ZERO, glam::DVec2::X, glam::DVec2::ONE, glam::DVec2::Y]);
    let rect = UVRect { u_min: -0.6, u_max: 0.6, v_min: 1., v_max: 2. };
    s.camera = CameraSpec::orthographic(P::X * 5., P::ZERO, 2.);
    let w = wrap_onto_host(&host, rect, WrapSpec::default(), &poly, ColorRgba::rgb(1., 0., 0.)).unwrap();
    s.decals.push(Decal::from(w).into());

    s.meshes[0].mesh = TriMesh3D::sphere(SphereSpec { center: 2. * P::X, radius: 0.15, u_segs: 24, v_segs: 12 });
    s.meshes[0].material.base_color.a = 1.;
    let panel = s.render_2d(VP).unwrap();
    assert_eq!(panel.polygons().next().unwrap().contours.len(), 2);
}

fn wrapped_square() -> std::sync::Arc<Decal> {
    let corners = vec![P::new(-1., -1., 0.), P::new(1., -1., 0.), P::new(1., 1., 0.), P::new(-1., 1., 0.)];
    Decal::from(WrappedPolygon3D {
        vertices_3d: corners,
        normals_3d: vec![P::Z; 4],
        uv_vertices: vec![],
        triangles: vec![[0, 1, 2], [0, 2, 3]],
        boundary_loop: vec![0, 1, 2, 3],
        fill_visible: ColorRgba::new(0., 1., 0., 0.96),
        surface_id: None,
    })
    .into()
}

#[test]
fn vector_decal_straddling_a_translucent_surface_changes_layer_at_the_intersection() {
    let mut scene = crossing(0.95);
    scene.meshes.truncate(1);
    scene.meshes[0].material.transparency = TransparencyMode::PerSheetGroup;
    scene.decals.push(wrapped_square());
    for cam in [scene.camera, CameraSpec::perspective(P::Z * 5., P::ZERO, 36.)] {
        scene.camera = cam;
        let panel = scene.render_2d(VP).unwrap();
        assert_eq!(
            panel.leaves().map(|p| p.source.role).collect::<Vec<_>>(),
            [PaintRole::Decal, PaintRole::Surface, PaintRole::Decal]
        );
        let behind = &panel.polygons().next().unwrap().contours;
        assert!(!behind.is_empty() && behind.iter().flatten().all(|p| p.x >= 100. - 1e-5));
        let visible = &panel.polygons().nth(1).unwrap().contours;
        assert!(visible.iter().flatten().any(|p| p.x < 99.));
        let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let svg = write_vector_svg(200., 200., &panels, Default::default()).expect("SVG export");
        let ink: Vec<_> = svg.match_indices("fill-opacity=\"0.96\"").map(|(i, _)| i).collect();
        assert_eq!(ink.len(), 2);
        let surface = svg.find("opacity=\"0.95\"").unwrap();
        assert!(ink[0] < surface && surface < ink[1]);
    }
}

#[test]
fn multiple_translucent_layers_do_not_duplicate_vector_decal_ink() {
    let mut scene = crossing(0.95);
    scene.decals.push(wrapped_square());
    for (i, m) in scene.meshes.iter_mut().enumerate() {
        for v in &mut m.mesh.vertices {
            v.pos.z = 1. + i as f64
        }
    }
    for _ in 0..2 {
        let panel = scene.render_2d(VP).unwrap();
        assert_eq!(
            panel.leaves().map(|p| p.source.role).collect::<Vec<_>>(),
            [PaintRole::Decal, PaintRole::Surface, PaintRole::Surface]
        );
        scene.meshes.reverse();
    }
}

#[test]
fn glb_contains_exact_cone_geometry_without_camera_baking() {
    let mut s = test_sphere_scene();
    s.meshes[0].mesh = build_cone(ConeSpec {
        center: P::ZERO,
        r_bottom: 1.,
        r_top: 0.,
        height: 2.,
        u_segs: 24,
        v_segs: 2,
        capped: true,
        apex_eps_ratio: 0.,
    });
    let glb = mathdraw_export::write_scene_glb(&s);
    let n = u32::from_le_bytes(glb[12..16].try_into().unwrap()) as usize;
    let doc: serde_json::Value = serde_json::from_slice(&glb[20..20 + n]).unwrap();
    let prim = &doc["meshes"][0]["primitives"][0];
    for name in ["POSITION", "NORMAL"] {
        let i = prim["attributes"][name].as_u64().unwrap() as usize;
        assert_eq!(doc["accessors"][i]["count"], s.meshes[0].mesh.vertices.len());
    }
    s.camera = CameraSpec::perspective(P::X * 4., P::ZERO, 45.);
    assert_eq!(glb, mathdraw_export::write_scene_glb(&s));
}

#[test]
fn hidden_dash_phase_survives_glass_layer_changes_and_color_samples() {
    let mut s = test_sphere_scene();
    let pane = |w: f64, z: f64| {
        build_polyhedron(
            &[P::new(-w, -1., z), P::new(w, -1., z), P::new(w, 1., z), P::new(-w, 1., z)],
            &[vec![0, 1, 2, 3]],
        )
        .unwrap()
    };
    s.meshes[0].mesh = pane(1., 2.);
    let mut narrow = s.meshes[0].clone();
    narrow.mesh = pane(0.25, 1.);
    s.meshes.push(narrow);
    let red = ColorRgba::rgb(1., 0., 0.);
    let blue = ColorRgba::rgb(0., 0., 1.);
    s.curves.push(Curve3D {
        points: vec![-P::X * 0.8, P::ZERO, P::X * 0.8],
        visible_stroke: StrokeStyle::solid(blue, 1.),
        hidden_stroke: Some(mathdraw_core::HiddenStroke::InScene(StrokeStyle::dashed(red, 1., 4., 3.))),
        markers: vec![],
        vertex_colors: None,
    });
    for colored in [false, true] {
        s.curves[0].vertex_colors = colored.then(|| vec![blue, red, blue]);
        let panel = s.render_2d(VP).unwrap();
        let mut offsets =
            panel.curves().flat_map(|c| c.segments.iter().map(|seg| seg.dash_offset_pt)).collect::<Vec<_>>();
        offsets.sort_by(f64::total_cmp);
        assert_eq!(offsets, vec![0., 27.5, 52.5]);
        let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let svg = write_vector_svg(200., 200., &ps, Default::default()).expect("SVG export");
        let pdf = write_vector_pdf(200., 200., &ps, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
        let content = page_ops(&pdf);
        let scale = mathdraw_core::ScreenTolerancePt::PDF_PATH_GRID_PER_PT;
        let unit = 1. / scale;
        let dash = |phase: f64| format!("[{} {}] {} d", 4. * scale, 3. * scale, phase * scale);
        assert!(content.contains(&format!("{unit} 0 0 {unit} 0 0 cm")));
        assert!(content.contains(&format!("{scale} w")));
        for phase in [6.5, 3.5] {
            assert!(content.contains(&dash(phase)));
            assert!(svg.contains(&format!(r#"stroke-dashoffset="{phase}""#)));
        }
        if colored {
            assert!(content.contains(&dash(5.)));
            assert!(svg.contains(r#"stroke-dashoffset="5""#));
        }
    }
}

#[test]
fn translucent_color_samples_share_one_stroke_opacity() {
    let mut s = test_sphere_scene();
    s.meshes.clear();
    let red = ColorRgba::rgb(1., 0., 0.);
    let blue = ColorRgba::rgb(0., 0., 1.);
    let ink = ColorRgba::new(0., 0., 0., 0.5);
    s.curves.push(Curve3D {
        points: vec![-P::X * 0.02, P::ZERO, P::X * 0.02],
        visible_stroke: StrokeStyle::dashed(ink, 1.25, 2.8, 2.2),
        hidden_stroke: None,
        markers: vec![],
        vertex_colors: Some(vec![red, red, blue]),
    });
    let panel = s.render_2d(VP).unwrap();
    let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
    let svg = write_vector_svg(200., 200., &ps, Default::default()).expect("SVG export");
    assert_eq!(svg.matches(r#"<g opacity="0.5">"#).count(), 1);
    let group = svg.split_once(r#"<g opacity="0.5">"#).unwrap().1.split_once("</g>").unwrap().0;
    assert_eq!(group.matches(r#"stroke-opacity="1""#).count(), 2);
    assert!(!svg.contains(r#"stroke-opacity="0.5""#));
    let pdf = write_vector_pdf(200., 200., &ps, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
    let form = content(&pdf, "/XO0");
    let page = page_ops(&pdf);
    assert_eq!(String::from_utf8_lossy(&pdf).matches("/Subtype /Form").count(), 1);
    let half = format!("/GS{0}_{0} gs", 0.5_f32.to_bits());
    assert!(!form.contains(&half));
    assert_eq!(form.matches(" RG").count(), 2);
    assert_eq!(page.matches(&half).count(), 1);
    assert_eq!(page.matches(" Do").count(), 1);
}

#[test]
fn svg_hairlines_are_visible_and_background_precedes_ink() {
    let mut scene = test_sphere_scene();
    let hairline = StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 0.);
    scene.meshes[0].material.mesh_edge = Some(MeshEdge::ParameterGrid(hairline));
    let panel = scene
        .render_with(VP, RenderSpec { background: Some(ColorRgba::rgb(0., 1., 0.)), ..Default::default() })
        .unwrap();
    let panels = [ViewportPanel { scene: &panel, offset_x_pt: 0., offset_y_pt: 0. }];
    let svg = write_vector_svg(200., 200., &panels, Default::default()).expect("SVG export");
    let bg = svg.find("fill=\"#00ff00\"").unwrap();
    let edge = svg.find("stroke-width=\"1px\" vector-effect=\"non-scaling-stroke\"").unwrap();
    assert!(bg < edge);
    assert!(svg.contains("@media screen and (min-resolution:"));
    for width in ["0.50000", "0.25000", "0.12500"] {
        assert!(svg.contains(&format!(r#"[vector-effect="non-scaling-stroke"] {{stroke-width:{width}px"#)));
    }
    assert!(!svg.contains("stroke-width=\"0.00\""));
}

#[test]
fn identical_panels_share_forms_only_for_the_same_drawing() {
    let mut scene = test_sphere_scene();
    scene.meshes[0].material.shading = ShadingMode::Gouraud;
    let drawing = scene.render_2d((80., 80.)).unwrap();
    let copy = drawing.clone();
    let panels = [
        ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &drawing },
        ViewportPanel { offset_x_pt: 90., offset_y_pt: 15., scene: &drawing },
        ViewportPanel { offset_x_pt: 180., offset_y_pt: 0., scene: &copy },
    ];
    let svg = write_vector_svg(270., 100., &panels, Default::default()).expect("SVG export");
    assert!(svg.contains(r##"<use href="#panel_0" x="90" y="-15"/>"##));
    assert!(svg.contains("vp_2") && !svg.contains("vp_1"));
    let pdf = write_vector_pdf(270., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
    let data = String::from_utf8_lossy(&pdf);
    let single =
        write_vector_pdf(270., 100., &panels[..1], mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
    let one = String::from_utf8_lossy(&single);
    assert_eq!(data.matches("/Subtype /Form").count(), one.matches("/Subtype /Form").count() * 2 + 1);
    assert_eq!(data.matches("/ShadingType 4").count(), one.matches("/ShadingType 4").count() * 2);
}

#[test]
fn back_facing_wall_is_painted_after_the_floor_behind_it() {
    let mut scene = crossing(1.);
    for v in &mut scene.meshes[0].mesh.vertices {
        v.pos.z = 0.;
    }
    let wall = &mut scene.meshes[1];
    for v in &mut wall.mesh.vertices {
        v.pos.z = 1.;
        // Leave part of the floor visible so its paint order is observable.
        v.pos.x *= 0.75;
    }
    for t in &mut wall.mesh.indices {
        t.swap(1, 2);
    }
    wall.material.back_color = Some(ColorRgba::rgb(0., 1., 0.));
    for _ in 0..2 {
        let panel = scene.render_2d(VP).unwrap();
        let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let svg = write_vector_svg(200., 200., &ps, Default::default()).expect("SVG export");
        assert!(svg.find("#ff0000").unwrap() < svg.find("#00ff00").unwrap());
        scene.meshes.reverse();
    }
}

#[test]
fn empty_overlay_clip_suppresses_vector_drawing_in_pdf_and_svg() {
    let tri = Path2DItem {
        cmds: vec![
            PathCmd::MoveTo { x: 0.0, y: 0.0 },
            PathCmd::LineTo { x: 50.0, y: 50.0 },
            PathCmd::LineTo { x: 0.0, y: 50.0 },
            PathCmd::Close,
        ],
        fill: Some(ColorRgba::rgb(0.0, 0.0, 0.0)),
        fill_rule: mathdraw_core::FillRule::NonZero,
        stroke: None,
        dash_offset_pt: 0.0,
    };
    let mut panel = RenderedScene2D::empty((100., 100.));
    panel.push_overlay(Overlay2DLayer {
        clip_cmds: Some(vec![]),
        nodes: vec![OverlayNode::Path(tri)],
        ..Default::default()
    });
    let ps = [ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &panel }];
    let svg_empty = write_vector_svg(100.0, 100.0, &ps, Default::default()).expect("SVG export");
    assert!(!svg_empty.contains("#000000"), "empty clip must suppress SVG overlay fill");
    let pdf_empty =
        write_vector_pdf(100.0, 100.0, &ps, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;

    let Ink::Group(group) = &mut panel.layers[0].paint[0].ink else { unreachable!() };
    group.clip = None;
    let ps_unclipped = [ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &panel }];
    let svg_open = write_vector_svg(100.0, 100.0, &ps_unclipped, Default::default()).expect("SVG export");
    assert!(svg_open.contains("#000000"), "None clip must draw SVG overlay fill");
    let pdf_open =
        write_vector_pdf(100.0, 100.0, &ps_unclipped, mathdraw_export::PdfTextMode::PdfOutlines).expect("PDF export").0;
    assert!(pdf_empty.len() < pdf_open.len(), "empty-clipped PDF must omit triangle stream");
}

#[test]
fn unified_overlay_tree_transparency_group_evenodd_and_tribatch_across_pdf_svg_mdva() {
    use glam::DVec2;
    use mathdraw_core::{FillRule, Overlay2DLayer, OverlayNode, Path2DItem, PathCmd, ProjectedTri2D, RenderedScene2D};
    use mathdraw_export::display_list::{lower_page_to_sink, DisplayFillRule, RecordedOp, RecordingSink, ResolvedPage};
    use mathdraw_export::{write_vector_pdf, write_vector_svg, PdfTextMode, ViewportPanel};

    let clip_rect = vec![
        PathCmd::MoveTo { x: 10.0, y: 10.0 },
        PathCmd::LineTo { x: 90.0, y: 10.0 },
        PathCmd::LineTo { x: 90.0, y: 90.0 },
        PathCmd::LineTo { x: 10.0, y: 90.0 },
        PathCmd::Close,
    ];
    let tri = ProjectedTri2D::from_display(
        [DVec2::new(20.0, 20.0), DVec2::new(80.0, 20.0), DVec2::new(50.0, 80.0)],
        [ColorRgba::rgb(0.9, 0.2, 0.2), ColorRgba::rgb(0.2, 0.9, 0.2), ColorRgba::rgb(0.2, 0.2, 0.9)],
    );
    let inner_path = Path2DItem {
        cmds: vec![
            PathCmd::MoveTo { x: 25.0, y: 25.0 },
            PathCmd::LineTo { x: 75.0, y: 25.0 },
            PathCmd::LineTo { x: 75.0, y: 75.0 },
            PathCmd::LineTo { x: 25.0, y: 75.0 },
            PathCmd::Close,
            // The two rings have the same winding. Only even-odd leaves a hole.
            PathCmd::MoveTo { x: 30.0, y: 30.0 },
            PathCmd::LineTo { x: 35.0, y: 30.0 },
            PathCmd::LineTo { x: 35.0, y: 35.0 },
            PathCmd::LineTo { x: 30.0, y: 35.0 },
            PathCmd::Close,
        ],
        fill: Some(ColorRgba::rgb(0.1, 0.4, 0.8)),
        fill_rule: FillRule::EvenOdd,
        stroke: None,
        dash_offset_pt: 0.0,
    };
    let child_group = Overlay2DLayer {
        clip_cmds: Some(clip_rect),
        clip_rule: FillRule::EvenOdd,
        opacity: 0.55,
        nodes: vec![OverlayNode::Path(inner_path), OverlayNode::TriBatch(vec![tri])],
    };
    let mut scene = RenderedScene2D::empty((100.0, 100.0));
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::Group(child_group)]));

    let panels = [ViewportPanel { scene: &scene, offset_x_pt: 0.0, offset_y_pt: 0.0 }];
    let (pdf_bytes, _) = write_vector_pdf(100.0, 100.0, &panels, PdfTextMode::PdfOutlines).expect("PDF");
    let pdf_str = String::from_utf8_lossy(&pdf_bytes);
    assert!(pdf_bytes.starts_with(b"%PDF-"));
    assert!(pdf_str.contains("/S /Transparency"), "PDF must emit isolated transparency group");
    assert!(pdf_str.contains("/ShadingType 4"), "PDF must emit Type 4 Gouraud shading for OverlayNode::TriBatch");

    let svg = write_vector_svg(100.0, 100.0, &panels, Default::default()).expect("SVG export");
    assert!(svg.contains(r#"<g opacity="0.55">"#), "SVG must emit opacity group");
    assert!(svg.contains(r#"clip-rule="evenodd""#), "SVG must emit evenodd clip rule");
    assert!(svg.contains(r#"fill-rule="evenodd""#), "SVG must emit evenodd fill rule");

    let page =
        ResolvedPage { width_pt: 100.0, height_pt: 100.0, background: ColorRgba::rgb(1.0, 1.0, 1.0), panels: &panels };
    let mut sink = RecordingSink::default();
    lower_page_to_sink(&page, &mut sink).expect("lower");
    assert!(sink.ops.iter().any(|op| matches!(op, RecordedOp::PushGroup(a) if (*a - 0.55).abs() < 1e-4)));
    assert!(sink.ops.iter().any(|op| matches!(op, RecordedOp::PushClip(DisplayFillRule::EvenOdd, _))));
    assert!(sink.ops.iter().any(|op| matches!(op, RecordedOp::PathFill(DisplayFillRule::EvenOdd, _, _))));
    assert!(sink.ops.iter().any(|op| matches!(op, RecordedOp::TriBatch(ts) if ts.len() == 1)));
}

#[test]
fn crossing_glass_blends_once_over_an_unbroken_opaque_base() {
    let mut scene = crossing(1.);
    scene.meshes[1].material.base_color.a = 0.44;
    // Keep red at full intensity while varying green across the solid.
    // This exercises an actual Type 4 stream, including its antialiased clip.
    let solid = &mut scene.meshes[0].mesh;
    solid.vertex_colors = Some(solid.vertices.iter().map(|v| [1., (v.pos.x as f32 + 1.) * 0.25, 0.]).collect());
    for mesh in &mut scene.meshes {
        mesh.material.shading = ShadingMode::Gouraud;
    }
    for _ in 0..2 {
        let panel = scene.render_2d(VP).unwrap();
        // Check both interiors and the samples immediately beside the crossing.
        // Clipping both fills to opposite half-planes would let the page show through.
        for dx in [25., 0.01] {
            let left = colors_at(&panel, 100. - dx);
            let right = colors_at(&panel, 100. + dx);
            assert_eq!(left.len(), 2, "glass in front must blend once over the red plane");
            assert_eq!(right.len(), 1, "the opaque plane must occlude the blue glass");
            assert!(left[0].r > 0.99 && left[1].b > 0.99 && right[0].r > 0.99);
        }
        let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let pdf = write_vector_pdf(200., 200., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap().0;
        let ops = page_ops(&pdf);
        let calls: Vec<_> = ops.lines().filter(|l| l.ends_with(" sh") || l.ends_with(" Do")).collect();
        assert_eq!(calls.len(), 2, "one continuous base then one isolated overlay: {calls:?}");
        assert!(calls[0].ends_with(" sh") && calls[1].ends_with(" Do"));
        scene.meshes.reverse();
    }
}

#[test]
fn hidden_outlines_use_the_same_paint_order_in_pdf_svg_and_animation() {
    use mathdraw_export::display_list::{lower_page_to_sink, RecordedOp, RecordingSink, ResolvedPage};
    let mut scene = test_sphere_scene();
    let square = |w: f64, z: f64| {
        build_polyhedron(&[P::new(-w, -w, z), P::new(w, -w, z), P::new(w, w, z), P::new(-w, w, z)], &[vec![0, 1, 2, 3]])
            .unwrap()
    };
    scene.meshes[0].mesh = square(1., 1.);
    scene.meshes[0].material.transparency = TransparencyMode::WholeObjectGroup;
    let mut base = scene.meshes[0].clone();
    base.mesh = square(0.5, 0.);
    base.material.base_color.a = 1.;
    scene.meshes.push(base);
    let pen = StrokeStyle::dashed(ColorRgba::new(0., 1., 0., 0.75), 0.5, 2., 1.);
    let spec = RenderSpec { outline_visibility: LineVisibility::HiddenLine, ..Default::default() };
    for (placement, before) in [(HiddenStroke::InScene(pen.clone()), true), (HiddenStroke::AboveFills(pen), false)] {
        scene.meshes[1].hidden_silhouette_stroke = Some(placement);
        let panel = scene.render_with(VP, spec).unwrap();
        let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let pdf = write_vector_pdf(200., 200., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap().0;
        let ops = page_ops(&pdf);
        let stroke = ops.find("] 0 d").unwrap();
        let glass = ops.find(" Do").unwrap();
        assert_eq!(stroke < glass, before);
        let svg = write_vector_svg(200., 200., &panels, Default::default()).expect("SVG export");
        let stroke = svg.find("stroke-dasharray=").unwrap();
        let glass = svg.find(r#"<g opacity="0.5">"#).unwrap();
        assert_eq!(stroke < glass, before);
        let page =
            ResolvedPage { width_pt: 200., height_pt: 200., background: ColorRgba::rgb(1., 1., 1.), panels: &panels };
        let mut sink = RecordingSink::default();
        lower_page_to_sink(&page, &mut sink).unwrap();
        let stroke = sink
            .ops
            .iter()
            .position(|op| {
                matches!(op, RecordedOp::PathStroke(s, ..)
            if s.dash_pt == [2., 1.] && s.color.a == 0.75)
            })
            .unwrap();
        let glass = sink.ops.iter().position(|op| matches!(op, RecordedOp::PushGroup(0.5))).unwrap();
        assert_eq!(stroke < glass, before);
        let RecordedOp::PathStroke(_, _, path) = &sink.ops[stroke] else { unreachable!() };
        use mathdraw_export::display_list::DisplayPathCmd;
        assert!(path.iter().any(|p| matches!(p, DisplayPathCmd::LineTo(..))));
        assert!(!path.iter().any(|p| matches!(p, DisplayPathCmd::CubicTo(..))));
    }
}

#[test]
fn svg_parameter_grid_preserves_all_segments_and_the_opaque_mesh_uses_its_own_ink() {
    let mut scene = test_sphere_scene();
    let mat = &mut scene.meshes[0].material;
    mat.base_color.a = 1.;
    mat.mesh_edge = Some(MeshEdge::ParameterGrid(StrokeStyle::solid(ColorRgba::rgb(0., 1., 0.), 0.75)));
    let panel = scene.render_2d(VP).unwrap();
    let mut segments = Vec::new();
    for mesh in panel.meshes() {
        for edges in [&mesh.back_mesh_edges, &mesh.front_mesh_edges] {
            if !edges.is_empty() {
                segments.push(edges.len());
            }
        }
    }
    assert!(segments.iter().any(|count| *count > 1));
    let ps = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
    let svg = write_vector_svg(200., 200., &ps, Default::default()).expect("SVG export");
    let paths = svg
        .split("<path ")
        .filter(|item| item.split_once("/>").is_some_and(|(attrs, _)| attrs.contains(r##"stroke="#00ff00""##)));
    let counts: Vec<_> = paths.map(|raw| raw.split('"').nth(1).unwrap().matches('m').count()).collect();
    assert_eq!(counts, segments);
    assert!(svg.contains(r#"stroke="currentColor""#));
    assert!(svg.contains(r#"stroke-linejoin="bevel""#));
}

fn recorded(panel: &RenderedScene2D) -> Vec<mathdraw_export::display_list::RecordedOp> {
    use mathdraw_export::display_list::{lower_page_to_sink, RecordingSink, ResolvedPage};
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: panel }];
    let page =
        ResolvedPage { width_pt: 100., height_pt: 100., background: ColorRgba::new(0., 0., 0., 0.), panels: &panels };
    let mut sink = RecordingSink::default();
    lower_page_to_sink(&page, &mut sink).unwrap();
    sink.ops
}

fn projected_polys(mixed: bool) -> RenderedScene2D {
    let mut panel = RenderedScene2D::empty((100., 100.));
    let mut polys = vec![];
    if mixed {
        for (front_facing, x, color) in
            [(false, 5., ColorRgba::rgb(1., 0., 0.)), (true, 35., ColorRgba::rgb(0., 0., 1.))]
        {
            let a = glam::DVec2::new(x, 10.);
            let contours = vec![vec![a, a + 10. * glam::DVec2::X, a + 10. * glam::DVec2::Y]];
            polys.push(ProjectedPoly2D { front_facing, color, contours, tris: vec![] });
        }
    }
    let src = Source::new(SourceNode::Wrapped(0), PaintRole::Decal);
    panel.layers[0].paint.push(Paint::new(src, Ink::Polys(polys.into())));
    panel
}

#[test]
fn svg_paints_every_projected_polygon_including_mixed_sides_and_empty_batches() {
    for mixed in [true, false] {
        let panel = projected_polys(mixed);
        let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
        let svg = write_vector_svg(100., 100., &panels, Default::default()).unwrap();
        assert_eq!(svg.contains("#ff0000"), mixed);
        assert_eq!(svg.contains("#0000ff"), mixed);
        if mixed {
            assert!(svg.find("#ff0000") < svg.find("#0000ff"));
        }
    }
}

#[test]
fn display_list_keeps_both_polygon_sides_and_accepts_an_empty_batch() {
    use mathdraw_export::display_list::RecordedOp;
    for mixed in [false, true] {
        let colors: Vec<_> = recorded(&projected_polys(mixed))
            .into_iter()
            .filter_map(|op| match op {
                RecordedOp::PathFill(_, c, _) => Some(c.rgb8()),
                _ => None,
            })
            .collect();
        let expected = if mixed { vec![[255, 0, 0], [0, 0, 255]] } else { vec![] };
        assert_eq!(colors, expected);
    }
}

fn red_stamp() -> StampedAsset2D {
    let image = RasterImage2D { width: 1, height: 1, rgba: vec![255, 0, 0, 255], interpolate: true };
    let asset = Asset2D::Raster { width_pt: 1., height_pt: 1., image };
    StampedAsset2D::from_asset(&asset, [0., 0., 100., 100.], None)
}

#[test]
fn the_overlay_rule_alone_clips_direct_and_nested_raster_stamps() {
    use mathdraw_export::display_list::{DisplayFillRule, RecordedOp};
    let square = |a, b| {
        [
            PathCmd::MoveTo { x: a, y: a },
            PathCmd::LineTo { x: b, y: a },
            PathCmd::LineTo { x: b, y: b },
            PathCmd::LineTo { x: a, y: b },
            PathCmd::Close,
        ]
    };
    let clip = [square(10., 90.), square(30., 70.)].concat();
    for rule in [FillRule::NonZero, FillRule::EvenOdd] {
        let parity = usize::from(rule == FillRule::EvenOdd);
        for nested in [false, true] {
            let mut panel = RenderedScene2D::empty((100., 100.));
            let mut nodes = vec![OverlayNode::Stamp(red_stamp())];
            if nested {
                nodes = vec![OverlayNode::Group(Overlay2DLayer::from_nodes(nodes))];
            }
            panel.push_overlay(Overlay2DLayer { clip_cmds: Some(clip.clone()), clip_rule: rule, nodes, opacity: 1. });
            let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
            let svg = write_vector_svg(100., 100., &panels, Default::default()).unwrap();
            assert!(svg.contains("<image "));
            assert_eq!(svg.matches("clip-rule=\"evenodd\"").count(), parity);
            let (pdf, _) = write_vector_pdf(100., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap();
            let ops = page_ops(&pdf);
            assert!(ops.contains(" Do"));
            assert_eq!(ops.lines().filter(|l| *l == "W*").count(), parity);
            let ops = recorded(&panel);
            assert!(ops.iter().any(|op| matches!(op, RecordedOp::DrawRaster { .. })));
            assert_eq!(
                ops.iter().filter(|op| matches!(op, RecordedOp::PushClip(DisplayFillRule::EvenOdd, _))).count(),
                parity
            );
            assert_eq!(ops.iter().filter(|op| matches!(op, RecordedOp::PushClip(..))).count(), 2);
        }
    }
}

fn frame_error(panels: &[ViewportPanel<'_>]) -> String {
    use mathdraw_export::{display_list::ResolvedPage, ExportPolicy, MdvaSpec, MdvaWriter};
    let page = ResolvedPage { width_pt: 100., height_pt: 100., background: ColorRgba::rgb(1., 1., 1.), panels };
    let spec = MdvaSpec { expected_frames: 1, export_policy: ExportPolicy::PreserveAssets, ..Default::default() };
    let mut writer = MdvaWriter::new(std::io::Cursor::new(Vec::new()), spec).unwrap();
    writer.push_frame(0, &page).unwrap_err().to_string()
}

#[test]
fn invalid_raster_buffers_cannot_leave_dangling_references() {
    for wrapped in [false, true] {
        for (rgb, alpha) in [(3, 0), (3, 2), (2, 1), (4, 1)] {
            let mut panel = RenderedScene2D::empty((100., 100.));
            let mut stamp = red_stamp();
            let StampContent::Raster(r) = &mut stamp.content else { panic!() };
            r.rgb = vec![255; rgb].into();
            r.alpha = vec![255; alpha].into();
            if wrapped {
                let src = Source::new(SourceNode::Wrapped(0), PaintRole::Decal);
                panel.layers[0].paint.push(Paint::new(src, Ink::Raster(r.as_ref().clone().into())));
            } else {
                panel.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::Stamp(stamp)]));
            }
            let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
            assert!(matches!(
                write_vector_svg(100., 100., &panels, Default::default()),
                Err(RenderError::InvalidRaster(_))
            ));
            let err = write_vector_pdf(100., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap_err();
            assert_eq!(err.0, "INVALID_RASTER");
            assert!(frame_error(&panels).contains("invalid raster"));
        }
    }
}

fn invalid_glyph_scene() -> RenderedScene2D {
    use mathdraw_core::text::{shape_text, TextSpec};
    let spec = TextSpec { font: Default::default(), shaping: Default::default(), size_pt: 12. };
    let mut run = shape_text(&spec, "AB").unwrap();
    run.items[1].gid = u16::MAX;
    let asset = std::sync::Arc::new(run).asset(ColorRgba::rgb(1., 0., 0.));
    let stamp = StampedAsset2D::from_asset(&asset, [10., 10., 20., 12.], None);
    let mut panel = RenderedScene2D::empty((100., 100.));
    panel.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::Stamp(stamp)]));
    panel
}

#[test]
fn invalid_glyph_is_an_export_error_in_svg_and_pdf() {
    let panel = invalid_glyph_scene();
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
    let err = write_vector_pdf(100., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap_err();
    assert_eq!(err.0, "INVALID_GLYPH");
    let err = write_vector_svg(100., 100., &panels, Default::default()).unwrap_err();
    assert!(err.to_string().contains("INVALID_GLYPH"));
}

#[test]
fn invalid_glyph_does_not_panic_while_lowering_a_frame() {
    use mathdraw_export::display_list::{lower_page_to_sink, RecordingSink, ResolvedPage};
    let panel = invalid_glyph_scene();
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &panel }];
    let page =
        ResolvedPage { width_pt: 100., height_pt: 100., background: ColorRgba::rgb(1., 1., 1.), panels: &panels };
    let result = lower_page_to_sink(&page, &mut RecordingSink::default());
    assert!(matches!(result, Err(RenderError::Text(e)) if e.code == "INVALID_GLYPH"));
    assert!(frame_error(&panels).contains("INVALID_GLYPH"));
}

#[test]
fn a_translucent_sheet_only_builds_contours_for_sides_with_grid_ink() {
    let mut scene = test_sphere_scene();
    scene.meshes[0].material.transparency = TransparencyMode::PerSheetGroup;
    scene.meshes[0].material.shading = ShadingMode::Gouraud;
    for grid in [false, true] {
        scene.meshes[0].material.mesh_edge =
            grid.then(|| MeshEdge::ParameterGrid(StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 1.)));
        let panel = scene.render_2d(VP).unwrap();
        let sheets: Vec<_> = panel
            .leaves()
            .filter_map(|p| match &p.ink {
                Ink::Surface(s) => Some(s),
                _ => None,
            })
            .collect();
        assert!(!sheets.is_empty());
        assert_eq!(sheets.iter().any(|s| !s.edges().is_empty()), grid);
        for s in sheets {
            assert_eq!(s.contours().is_empty(), s.edges().is_empty());
        }
    }
}

#[test]
fn a_later_invalid_stamp_does_not_replace_an_earlier_pdf_failure() {
    let mut over_budget = RenderedScene2D::empty((100., 100.));
    over_budget.layers[0].tuning.visibility_budget = 1;
    let tri = ProjectedTri2D::from_display(
        [glam::DVec2::ZERO, glam::DVec2::X, glam::DVec2::Y],
        [ColorRgba::rgb(1., 0., 0.), ColorRgba::rgb(0., 1., 0.), ColorRgba::rgb(0., 0., 1.)],
    );
    over_budget.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(vec![tri])]));
    let bad_stamp = invalid_glyph_scene();
    let panels = [&over_budget, &bad_stamp].map(|scene| ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene });
    let err = write_vector_pdf(100., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines).unwrap_err();
    assert_eq!(err.0, "PDF_SHADING");
    assert!(err.1.contains("budget=1"));
}
