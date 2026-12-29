use glam::DVec3 as P;
use mathdraw_core::*;
use mathdraw_export::transform::*;
use std::sync::Arc;

const VP: (f64, f64) = (240., 200.);
fn sheet(z: f64, alpha: f32, _id: u64) -> SceneMesh {
    let mesh = TriMesh3D::from_param_grid(ParamSurfaceGrid {
        u_count: 2,
        v_count: 2,
        u_range: (0., 1.),
        v_range: (0., 1.),
        points: vec![[-1., -1., z], [1., -1., z], [-1., 1., z], [1., 1., z]],
        normals: vec![[0., 0., 1.]; 4],
        u_periodic: false,
        v_periodic: false,
    });
    let material = MaterialSpec {
        base_color: ColorRgba::new(1., 0., 0., alpha),
        back_color: None,
        specular: 0.,
        shininess: 24.,
        crease_angle_deg: 32.,
        cel_bands: None,
        mesh_edge: None,
        transparency: TransparencyMode::PerSheetGroup,
        shading: ShadingMode::Faceted,
    };
    SceneMesh { mesh, material, silhouette_stroke: None, hidden_silhouette_stroke: None }
}
fn scene(meshes: Vec<SceneMesh>, decals: Vec<Arc<Decal>>) -> Scene3D {
    Scene3D {
        meshes,
        decals,
        curves: vec![],
        markers_3d: vec![],
        overlays_2d: vec![],
        labels: vec![],
        camera: CameraSpec::orthographic(P::Z * 6., P::ZERO, 2.),
        lighting: Default::default(),
        tuning: Default::default(),
    }
}
fn line(points: Vec<P>) -> Curve3D {
    Curve3D {
        points,
        visible_stroke: StrokeStyle::solid(ColorRgba::rgb(1., 0., 0.), 1.),
        hidden_stroke: Some(HiddenStroke::InScene(StrokeStyle::solid(ColorRgba::rgb(0., 1., 0.), 0.5))),
        markers: vec![],
        vertex_colors: None,
    }
}

fn curve_panel(alpha: f32) -> Arc<RenderedScene2D> {
    let mut s = scene(vec![sheet(1., alpha, 1)], vec![]);
    let mut stroke = line(vec![-P::X * 1.6, P::X * 1.6]);
    stroke.hidden_stroke = Some(HiddenStroke::InScene(stroke.visible_stroke.clone()));
    s.meshes[0].silhouette_stroke = Some(stroke.visible_stroke.clone());
    s.curves = vec![stroke.clone(), stroke];
    s.curves[0].hidden_stroke = Some(HiddenStroke::AboveFills(s.curves[0].visible_stroke.clone()));
    s.render_2d(VP).unwrap().into()
}
fn place(scene: &Arc<RenderedScene2D>, path: &[usize]) -> Occurrence {
    Occurrence { path: path.to_vec(), scene: scene.clone() }
}
fn run(raw: &Arc<RenderedScene2D>, ops: Vec<Operation>) -> Transform {
    Transform::new(vec![place(raw, &[])], ops, 1 << 25, 2).unwrap()
}
fn stroke() -> Selection {
    Selection::Form { form: Form::Stroke }
}
fn select(conditions: Vec<Selection>) -> Operation {
    Operation::Rewrite { select: Selection::All { items: conditions } }
}
fn right() -> Vec<Selection> {
    vec![
        Selection::Panel { path: vec![2] },
        Selection::Node { node: SourceNode::Curve(1) },
        Selection::Roles { roles: vec![PaintRole::Curve] },
        Selection::Pen { pen: Pen::InScene },
        stroke(),
    ]
}
fn replace(v: &PaintView, width: f32) -> Reply {
    let mut p = v.path().unwrap().clone();
    p.dash_offset_pt = 0.;
    let pen = p.stroke.as_mut().unwrap();
    pen.color = ColorRgba::rgb(0., 0., 1.);
    pen.width_pt = width;
    Reply { id: v.id, edit: Edit::Replace { paths: vec![p] } }
}

#[test]
fn only_the_right_occurrence_of_the_second_in_scene_pen_changes() {
    let raw = curve_panel(0.5);
    let ps = vec![place(&raw, &[0]), place(&raw, &[2])];
    let mut tx = Transform::new(ps, vec![select(right())], 1 << 20, 1).unwrap();
    let views = tx.advance().unwrap().unwrap();
    assert_eq!(views.len(), 1);
    assert_eq!(views[0].source.pen, Pen::InScene);
    assert_eq!(views[0].panel, [2]);
    assert!(views[0].arc[0] > 0.);
    assert!(tx.resume(0, vec![replace(&views[0], 1.)]).unwrap().is_none());
    let panels = tx.finish().unwrap();
    assert!(Arc::ptr_eq(&panels[0].scene, &raw));
    let edited = &panels[1].scene;
    let roles =
        |s: &RenderedScene2D| s.leaves().map(|p| (p.source.role, p.source.node, p.source.pen)).collect::<Vec<_>>();
    assert_eq!(roles(&raw), roles(edited));
    let left = raw.leaves().find(|p| p.source.role == PaintRole::Surface).unwrap();
    let right = edited.leaves().find(|p| p.source.role == PaintRole::Surface).unwrap();
    let (Ink::Surface(a), Ink::Surface(b)) = (&left.ink, &right.ink) else { panic!() };
    assert!(Arc::ptr_eq(&a.mesh, &b.mesh));
    let ops = edited.leaves().collect::<Vec<_>>();
    let target = ops.iter().position(|p| p.source.pen == Pen::InScene).unwrap();
    let surface = ops.iter().position(|p| p.source.role == PaintRole::Surface).unwrap();
    let above = ops.iter().position(|p| p.source.pen == Pen::AboveFills).unwrap();
    assert!(target < surface && surface < above);
    let Ink::Path(p) = &ops[target].ink else { panic!() };
    assert_eq!(p.stroke.as_ref().unwrap().color.rgb8(), [0, 0, 255]);
    assert_eq!(ops[target].source.derived, vec![0]);
}

#[test]
fn thick_round_caps_keep_the_original_blocker_after_line_extraction() {
    let raw = curve_panel(1.);
    let keep = Selection::All { items: vec![Selection::Node { node: SourceNode::Curve(1) }, stroke()] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: keep }, select(vec![stroke()])]);
    let vs = tx.advance().unwrap().unwrap();
    assert_eq!(vs.len(), 2);
    assert_eq!(vs[0].end, Endpoint::Occluded);
    assert_eq!(vs[1].start, Endpoint::Occluded);
    tx.resume(1, vs.iter().map(|v| replace(v, 10.)).collect()).unwrap();
    let result = tx.finish().unwrap();
    let layer = &result[0].scene.layers[0];
    let end = |v: &PaintView, first: bool| {
        let c = &v.path().unwrap().cmds;
        match if first { c.first() } else { c.last() }.unwrap() {
            PathCmd::MoveTo { x, .. } | PathCmd::LineTo { x, .. } => *x,
            _ => panic!(),
        }
    };
    let (x, y) = (end(&vs[0], false), end(&vs[1], true));
    for p in &layer.paint {
        let Ink::Group(group) = &p.ink else { panic!("strokes must retain their clip") };
        let region = region_from_path(group.rule, AssetFlattenSpec::default(), group.clip.as_ref().unwrap()).unwrap();
        let pts = [[x - 2., 100.], [x + 2., 100.], [y - 2., 100.], [y + 2., 100.]];
        assert_eq!(
            region_sign(&region, &pts),
            [PointClass::Inside, PointClass::Outside, PointClass::Outside, PointClass::Inside]
        );
    }
    assert_eq!(result[0].scene.leaves().count(), 2);
}

#[test]
fn keep_and_empty_program_share_the_exact_input_and_allocation() {
    let raw = curve_panel(0.5);
    let mut tx = Transform::new(vec![place(&raw, &[])], vec![], 0, 1).unwrap();
    assert!(tx.advance().unwrap().is_none());
    assert!(Arc::ptr_eq(&raw, &tx.finish().unwrap()[0].scene));
    let mut tx = run(&raw, vec![select(vec![stroke()]), select(vec![Selection::Any { items: vec![] }])]);
    let vs = tx.advance().unwrap().unwrap();
    let keep = vs.iter().map(|v| Reply { id: v.id, edit: Edit::Keep }).collect();
    assert!(tx.resume(0, keep).unwrap().is_none());
    assert!(Arc::ptr_eq(&raw, &tx.finish().unwrap()[0].scene));
}

fn decorated() -> Arc<RenderedScene2D> {
    let mut raw = RenderedScene2D::empty(VP);
    let p = Path2DItem {
        cmds: vec![
            PathCmd::MoveTo { x: 10., y: 10. },
            PathCmd::LineTo { x: 80., y: 40. },
            PathCmd::LineTo { x: 10., y: 70. },
            PathCmd::Close,
        ],
        stroke: Some(StrokeStyle::dashed(ColorRgba::rgb(1., 0., 0.), 1., 4., 2.)),
        dash_offset_pt: 10.,
        fill: Some(ColorRgba::rgb(0., 0., 0.)),
        fill_rule: FillRule::EvenOdd,
    };
    let inner = Overlay2DLayer::from_nodes(vec![OverlayNode::Path(p)]);
    raw.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::Group(inner)]));
    Arc::new(raw)
}
#[test]
fn compound_path_splits_without_recursive_rewrite_or_restarting_dash() {
    let original = decorated();
    let pair = stack_scenes(&[&original, &original]).unwrap();
    let stack = Arc::new(stack_scenes(&[&pair, &original]).unwrap());
    let op = select(vec![Selection::Stack { path: vec![0, 1] }, Selection::Child { path: vec![0, 0] }, stroke()]);
    let mut tx = run(&stack, vec![op.clone(), op.clone()]);
    let views = tx.advance().unwrap().unwrap();
    assert_eq!(views.len(), 1);
    let item = &views[0];
    assert!(item.path().unwrap().fill.is_none());
    assert_eq!(item.phase, 4.);
    let mut p = item.path().unwrap().clone();
    p.dash_offset_pt = 0.;
    let reply = Reply { id: 0, edit: Edit::Replace { paths: vec![p.clone(), p] } };
    let again = tx.resume(0, vec![reply.clone()]).unwrap().unwrap();
    assert_eq!(again.len(), 2);
    for (i, v) in again.iter().enumerate() {
        assert_eq!(v.source.derived, vec![i]);
        assert_eq!(v.phase, 4.);
    }
    let keep = again.iter().map(|v| Reply { id: v.id, edit: Edit::Keep }).collect();
    tx.resume(1, keep).unwrap();
    let result = tx.finish().unwrap();
    let panel = &result[0].scene;
    assert_eq!(panel.leaves().count(), 5);
    let list = PaintIter::new(&panel.layers[1].paint).collect::<Vec<_>>();
    assert!(matches!(&list[0].ink,Ink::Path(p) if p.fill.is_some() && p.stroke.is_none()));
    let mut separate = run(&stack, vec![op.clone()]);
    separate.advance().unwrap();
    separate.resume(0, vec![reply]).unwrap();
    let mut next = run(&separate.finish().unwrap()[0].scene, vec![op]);
    assert_eq!(serde_json::to_vec(&again).unwrap(), serde_json::to_vec(&next.advance().unwrap().unwrap()).unwrap());
}
#[test]
fn unsupported_forms_and_invalid_final_edits_do_not_publish_partial_results() {
    let raw = curve_panel(0.5);
    let mut tx = run(&raw, vec![select(vec![])]);
    assert_eq!(tx.advance().unwrap_err().code, "INVALID_TRANSFORM_INPUT");
    let mut tx = run(&raw, vec![select(vec![stroke()])]);
    let v = tx.advance().unwrap().unwrap();
    let mut bad = v.iter().map(|p| replace(p, 2.)).collect::<Vec<_>>();
    bad.last_mut().unwrap().id = 0;
    assert_eq!(tx.resume(0, bad).unwrap_err().code, "INVALID_TRANSFORM_EDIT");
    assert!(tx.finish().is_err());
    let mut tx = run(&raw, vec![select(vec![Selection::Pen { pen: Pen::InScene }])]);
    let v = tx.advance().unwrap().unwrap();
    let mut bad = replace(&v[0], 9.);
    let Edit::Replace { paths } = &mut bad.edit else { panic!() };
    paths[0].cmds[0] = PathCmd::MoveTo { x: 10., y: 10. };
    assert_eq!(tx.resume(0, vec![bad]).unwrap_err().code, "UNSAFE_STROKE_EXPANSION");
    assert!(tx.finish().is_err());
    assert!(raw.curves().count() >= 2);
}

#[test]
fn dash_tracks_each_replacement_lane_in_source_order_across_glass_layers() {
    let mut s = scene(vec![sheet(2., 0.5, 1), sheet(1., 0.5, 2)], vec![]);
    let w = 0.25;
    s.meshes[1].mesh = build_polyhedron(
        &[P::new(-w, -1., 1.), P::new(w, -1., 1.), P::new(w, 1., 1.), P::new(-w, 1., 1.)],
        &[vec![0, 1, 2, 3]],
    )
    .unwrap();
    let mut c = line(vec![-P::X * 0.8, P::ZERO, P::X * 0.8]);
    c.hidden_stroke = Some(HiddenStroke::InScene(StrokeStyle::dashed(ColorRgba::rgb(0., 0., 0.), 1., 4., 3.)));
    s.curves.push(c);
    let raw = Arc::new(s.render_2d(VP).unwrap());
    let op = select(vec![Selection::Pen { pen: Pen::InScene }]);
    let mut tx = run(&raw, vec![op.clone(), op]);
    let views = tx.advance().unwrap().unwrap();
    assert_eq!(views.len(), 3);
    let first = views.iter().find(|v| v.arc[0] == 0.).unwrap();
    let dx = first.arc[1];
    let expected = 2. * (dx / 2.).hypot(5.);
    let replies = views
        .iter()
        .map(|v| {
            let mut p = v.path().unwrap().clone();
            p.dash_offset_pt = 0.;
            let mut q = p.clone();
            if v.arc[0] == 0. {
                let PathCmd::MoveTo { x, y } = p.cmds[0] else { panic!() };
                q.cmds.insert(1, PathCmd::LineTo { x: x + dx / 2., y: y + 5. });
            }
            Reply { id: v.id, edit: Edit::Replace { paths: vec![p, q] } }
        })
        .collect();
    let again = tx.resume(0, replies).unwrap().unwrap();
    assert_eq!(again.len(), 6);
    for v in again.iter().filter(|v| v.arc[0] > 0.) {
        let offset = if v.source.derived[0] == 0 { v.arc[0] } else { v.arc[0] + expected - dx };
        assert!((v.phase as f64 - offset.rem_euclid(7.)).abs() < 0.0001);
    }
}

#[test]
fn bands_and_contours_preserve_group_alpha_edges_and_thread_independence() {
    let mut m = sheet(0., 0.6, 3);
    m.mesh = TriMesh3D::sphere(SphereSpec { center: P::ZERO, radius: 1., u_segs: 24, v_segs: 14 });
    m.material.shading = ShadingMode::Gouraud;
    m.material.transparency = TransparencyMode::WholeObjectGroup;
    let mut s = scene(vec![m], vec![]);
    let spec = IsoBandSpec {
        bands: 8,
        gamma: 0.9,
        channel: ScalarChannel::Luminance,
        min_area_pt2: 0.5,
        rdo: RdoProfile { max_err_pt: 0.6, qp_pt: 0.5, lambda: 0.03 },
    };
    let pen = StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 1.);
    let contour = ContourSpec {
        levels: 7,
        gamma: 1.,
        channel: spec.channel,
        stroke: pen.clone(),
        base_fill: Some(pen.color),
        rdo: Some(spec.rdo),
    };
    let measure = |scene: &Scene3D, threads, op| {
        let panel = scene.render_2d(VP).unwrap();
        let mut tx =
            Transform::new(vec![Occurrence { path: vec![], scene: panel.into() }], vec![op], 1 << 27, threads).unwrap();
        assert!(tx.advance().unwrap().is_none());
        let result = tx.finish().unwrap();
        let raw = &result[0].scene;
        let panels = [mathdraw_export::ViewportPanel { scene: raw, offset_x_pt: 0., offset_y_pt: 0. }];
        let pdf = mathdraw_export::write_vector_pdf(240., 200., &panels, mathdraw_export::PdfTextMode::PdfOutlines)
            .unwrap()
            .0;
        assert!(String::from_utf8_lossy(&pdf).contains("/S /Transparency"));
        let svg = mathdraw_export::write_vector_svg(240., 200., &panels, Default::default()).unwrap();
        assert!(raw.leaves().all(|p| !matches!(p.ink, Ink::Surface(_))));
        (raw.clone(), svg)
    };
    let select = Selection::Form { form: Form::Mesh };
    let wash = Operation::MakeBands { select: select.clone(), spec };
    for op in [wash.clone(), Operation::MakeContours { select, spec: contour }] {
        let (_, a) = measure(&s, 1, op.clone());
        let (_, b) = measure(&s, 3, op);
        assert!(a == b);
        assert_eq!(a.matches("opacity=\"0.6\"").count(), 1);
    }
    s.meshes[0].material.transparency = TransparencyMode::PerSheetGroup;
    s.meshes[0].material.mesh_edge = Some(MeshEdge::TriangleEdges(pen));
    let (raw, _) = measure(&s, 1, wash);
    assert!(raw.layers[0].paint.iter().any(
        |p| matches!(&p.ink,Ink::Group(g) if g.clip.is_some() && g.items.iter().any(|p|p.source.role==PaintRole::Edge))
    ));
}
#[test]
fn a_recolour_keeps_the_unedited_sibling_clip_and_simplifying_a_join_keeps_its_round_cap() {
    let raw = curve_panel(1.);
    let target = Selection::All { items: vec![Selection::Node { node: SourceNode::Curve(1) }, stroke()] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: target }, select(vec![stroke()])]);
    let vs = tx.advance().unwrap().unwrap();
    let edits = vec![replace(&vs[0], 1.), Reply { id: 1, edit: Edit::Keep }];
    tx.resume(1, edits).unwrap();
    let panel = &tx.finish().unwrap()[0].scene;
    assert_eq!(panel.leaves().count(), 2);
    assert!(panel.layers[0].paint.iter().all(|p| matches!(&p.ink,Ink::Group(g) if g.clip.is_some())));

    let glass = curve_panel(0.5);
    let select = Selection::Pen { pen: Pen::InScene };
    let mut tx = run(&glass, vec![Operation::Rewrite { select }]);
    let vs = tx.advance().unwrap().unwrap();
    let mut edit = replace(&vs[0], 1.);
    let Edit::Replace { paths } = &mut edit.edit else { unreachable!() };
    paths[0].cmds.insert(1, PathCmd::LineTo { x: 92., y: 100.1 });
    tx.resume(0, vec![edit]).unwrap();
    let panel = &tx.finish().unwrap()[0].scene;
    assert!(matches!(&panel.layers[0].paint[0].ink, Ink::Path(_)), "a protected join is not an omitted interval");
}

#[test]
fn changing_the_middle_of_a_cubic_cannot_draw_behind_the_board() {
    let raw = curve_panel(1.);
    let sel = Selection::All { items: vec![Selection::Node { node: SourceNode::Curve(1) }, stroke()] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: sel }, select(vec![stroke()])]);
    let vs = tx.advance().unwrap().unwrap();
    let mut reply = replace(&vs[0], 2.);
    let Edit::Replace { paths } = &mut reply.edit else { unreachable!() };
    let PathCmd::LineTo { x, y } = *paths[0].cmds.last().unwrap() else { panic!() };
    paths[0].cmds.truncate(1);
    paths[0].cmds.push(PathCmd::CubicTo { x1: x + 56., y1: y, x2: x + 28., y2: y, x, y });
    tx.resume(1, vec![reply, Reply { id: 1, edit: Edit::Keep }]).unwrap();
    let panel = &tx.finish().unwrap()[0].scene;
    let Ink::Group(g) = &panel.layers[0].paint[0].ink else { panic!() };
    let region = region_from_path(g.rule, AssetFlattenSpec::default(), g.clip.as_ref().unwrap()).unwrap();
    assert_eq!(region_sign(&region, &[[x + 14., y], [x - 4., y]]), [PointClass::Outside, PointClass::Inside]);
}
#[test]
fn a_diagonal_outline_clips_against_the_external_rim_after_dropping_surfaces() {
    let mut base = sheet(0., 1., 0);
    base.mesh = build_polyhedron(
        &[P::new(-1.6, -0.4, 0.), P::new(0., 0.4, 0.), P::new(0., 0.8, 0.), P::new(-1.6, 0., 0.)],
        &[vec![0, 1, 2, 3]],
    )
    .unwrap();
    base.silhouette_stroke = Some(StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 1.));
    let raw = Arc::new(scene(vec![base, sheet(1., 1., 1)], vec![]).render_2d(VP).unwrap());
    let sel = Selection::Roles { roles: vec![PaintRole::Outline] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: sel.clone() }, Operation::Rewrite { select: sel }]);
    let vs = tx.advance().unwrap().unwrap();
    assert!(vs.iter().any(|v| [v.start, v.end].contains(&Endpoint::Occluded)));
    tx.resume(1, vs.iter().map(|v| replace(v, 14.)).collect()).unwrap();
    let scene = &tx.finish().unwrap()[0].scene;
    let mut checks = 0;
    for (v, p) in vs.iter().zip(&scene.layers[0].paint) {
        let Ink::Group(g) = &p.ink else { panic!("missing outline clip") };
        let region = region_from_path(g.rule, AssetFlattenSpec::default(), g.clip.as_ref().unwrap()).unwrap();
        // Test both sides within the ink of each cap at y=95 and y=115.
        // A section perpendicular to the tangent gets both points wrong.
        let y = if v.start == Endpoint::Occluded { 115. } else { 95. };
        assert_eq!(region_sign(&region, &[[71., y - 5.], [69., y + 5.]]), [PointClass::Outside, PointClass::Inside]);
        checks += 1;
    }
    assert_eq!(checks, 2);
}

#[test]
fn a_continuation_is_not_a_cut_plane_through_a_returning_path() {
    let raw = curve_panel(0.5);
    let mut tx = run(&raw, vec![select(vec![Selection::Pen { pen: Pen::InScene }])]);
    let views = tx.advance().unwrap().unwrap();
    let v = &views[0];
    assert_eq!((v.start, v.end), (Endpoint::Join, Endpoint::Join));
    let mut reply = replace(v, 2.);
    let Edit::Replace { paths } = &mut reply.edit else { panic!() };
    paths[0].cmds.insert(1, PathCmd::CubicTo { x1: 40., y1: 40., x2: 105., y2: 50., x: 105., y: 90. });
    tx.resume(0, vec![reply]).unwrap();
    let source = &tx.finish().unwrap()[0].scene;
    assert!(matches!(source.layers[0].paint[0].ink, Ink::Path(_)));
}

#[test]
fn clipped_grid_edges_keep_their_source_and_the_foreground_rim() {
    let mut base = sheet(0., 1., 0);
    base.mesh = build_polyhedron(
        &[P::new(-1.6, -0.4, 0.), P::new(0., 0.4, 0.), P::new(0., 0.8, 0.), P::new(-1.6, 0., 0.)],
        &[vec![0, 1, 2, 3]],
    )
    .unwrap();
    base.material.mesh_edge = Some(MeshEdge::TriangleEdges(StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 1.)));
    let raw = Arc::new(scene(vec![base, sheet(1., 1., 1)], vec![]).render_2d(VP).unwrap());
    let sel = Selection::Roles { roles: vec![PaintRole::Edge] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: sel.clone() }, Operation::Rewrite { select: sel }]);
    let vs = tx.advance().unwrap().unwrap();
    assert!(vs.len() >= 3);
    assert!(vs.iter().all(|v| v.path().unwrap().cmds.len() == 2 && v.arc[1] > v.arc[0]));
    assert!(vs.iter().any(|v| [v.start, v.end].contains(&Endpoint::Occluded)));
    assert_ne!(vs[0].stroke_id, vs[1].stroke_id);
    tx.resume(1, vs.iter().map(|v| replace(v, 14.)).collect()).unwrap();
    let scene = &tx.finish().unwrap()[0].scene;
    let g = scene.layers[0]
        .paint
        .iter()
        .find_map(|p| match &p.ink {
            Ink::Group(g) => Some(g),
            _ => None,
        })
        .unwrap();
    let region = region_from_path(g.rule, AssetFlattenSpec::default(), g.clip.as_ref().unwrap()).unwrap();
    assert_eq!(region_sign(&region, &[[71., 90.], [69., 100.]]), [PointClass::Outside, PointClass::Inside]);
}

#[test]
fn a_local_occlusion_does_not_erase_a_loop_over_the_same_surface() {
    let mut s = scene(vec![sheet(1., 1., 0)], vec![]);
    // This path exits the sheet on the left, travels behind it and is
    // interrupted on re-entry. Its first leg is visibly in front.
    let mut c = line(vec![P::new(0., 0.6, 2.), P::new(-1.5, 0.6, 2.), P::new(-1.5, 0., 0.), P::ZERO]);
    c.hidden_stroke = None;
    s.curves.push(c);
    let raw = Arc::new(s.render_2d(VP).unwrap());
    let sel = Selection::Roles { roles: vec![PaintRole::Curve] };
    let mut tx = run(&raw, vec![Operation::KeepOnly { select: sel.clone() }, Operation::Rewrite { select: sel }]);
    let views = tx.advance().unwrap().unwrap();
    tx.resume(1, views.iter().map(|v| replace(v, 6.)).collect()).unwrap();
    let scene = &tx.finish().unwrap()[0].scene;
    let Ink::Group(g) = &scene.layers[0].paint[0].ink else { panic!("missing board mask") };
    let region = region_from_path(g.rule, AssetFlattenSpec::default(), g.clip.as_ref().unwrap()).unwrap();
    assert_eq!(region_sign(&region, &[[71., 100.], [109., 130.]]), [PointClass::Outside, PointClass::Inside]);
}
