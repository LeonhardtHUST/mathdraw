//! A compact colour field must respect holes, paint order and explicit masks.
use glam::DVec2 as P;
use mathdraw_core::{Band, Ink, Paint, Path2DItem};
use mathdraw_core::{ColorRgba, FillRule, Overlay2DLayer, OverlayNode, PathCmd, ProjectedTri2D, RenderedScene2D};
use mathdraw_export::transform::*;
use std::sync::Arc;

fn field(spec: IsoBandSpec) -> Operation {
    Operation::MakeBands { select: Selection::Form { form: Form::Mesh }, spec }
}

fn transaction(raw: &RenderedScene2D, ops: Vec<Operation>) -> Transform {
    let placed = Occurrence { path: vec![], scene: Arc::new(raw.clone()) };
    Transform::new(vec![placed], ops, 16 << 20, 2).unwrap()
}

fn wash_scene(raw: &RenderedScene2D, spec: IsoBandSpec) -> Arc<RenderedScene2D> {
    let mut tx = transaction(raw, vec![field(spec)]);
    assert!(tx.advance().unwrap().is_none());
    tx.finish().unwrap().pop().unwrap().scene
}

fn bands(scene: &RenderedScene2D) -> &[Band] {
    let mut families =
        scene.leaves().filter_map(|p| if let Ink::Bands(bs) = &p.ink { Some(bs.as_slice()) } else { None });
    let first = families.next().unwrap();
    assert!(families.next().is_none());
    first
}

fn rewrite() -> Operation {
    Operation::Rewrite { select: Selection::Form { form: Form::Band } }
}

#[test]
fn adjacent_levels_are_disjoint_even_when_fill_will_be_replaced_by_hatching() {
    let mut cells = rect(0., 0., 32., 32.);
    for tri in &mut cells {
        tri.vertex_colors = tri.p.map(|p| {
            let gray = (p.y / 32.) as f32;
            ColorRgba::rgb(gray, gray, gray)
        });
    }
    let mut scene = RenderedScene2D::empty((32., 32.));
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(cells.to_vec())]));
    let mut tx = transaction(&scene, vec![field(wash()), rewrite()]);
    let views = tx.advance().unwrap().unwrap();
    let mut extents = Vec::new();
    for view in views.iter() {
        let band = view.band().unwrap();
        let ys = band.regions.iter().flat_map(|c| &c.outer).map(|p| p[1]);
        extents.push(ys.fold((32.0_f64, 0.0_f64), |(a, b), y| (a.min(y), b.max(y))));
    }
    assert_eq!(extents, [(0., 8.), (8., 16.), (16., 24.), (24., 32.)]);
}

fn wash() -> IsoBandSpec {
    IsoBandSpec {
        bands: 4,
        gamma: 1.,
        channel: ScalarChannel::Luminance,
        min_area_pt2: 0.5,
        rdo: RdoProfile { max_err_pt: 0.65, qp_pt: 0.5, lambda: 0.035 },
    }
}

fn rect(x: f64, y: f64, w: f64, h: f64) -> [ProjectedTri2D; 2] {
    let (a, b, c, d) = (P::new(x, y), P::new(x + w, y), P::new(x + w, y + h), P::new(x, y + h));
    [[a, b, c], [a, d, c]].map(|p| ProjectedTri2D::from_display(p, [ColorRgba::rgb(0., 0.35, 0.8); 3]))
}

#[test]
fn iso_band_closes_subquantum_cracks_but_preserves_real_holes_and_the_explicit_mask() {
    let mut raw = RenderedScene2D::empty((100., 100.));
    // A frame with a real central opening. Each vertical joint has a small
    // projection error. Its two banks quantize to exactly the same point.
    let gap = 0.00001;
    let tris = [
        rect(0., 0., 10., 40.),
        rect(10. + gap, 0., 20. - 2. * gap, 10.),
        rect(10. + gap, 30., 20. - 2. * gap, 10.),
        rect(30., 0., 10., 40.),
    ]
    .concat();
    let clip = vec![
        PathCmd::MoveTo { x: 0.1234, y: 0. },
        PathCmd::LineTo { x: 40., y: 0. },
        PathCmd::LineTo { x: 10., y: 35. },
        PathCmd::Close,
    ];
    raw.push_overlay(Overlay2DLayer {
        nodes: vec![OverlayNode::TriBatch(tris)],
        clip_cmds: Some(clip.clone()),
        clip_rule: FillRule::EvenOdd,
        opacity: 0.52,
    });
    let mut precise = wash();
    precise.rdo.qp_pt = 0.;
    let separate = wash_scene(&raw, precise);
    let [Band { path: original, .. }] = bands(&separate) else { panic!("one band") };
    assert_eq!(original.cmds.iter().filter(|c| matches!(c, PathCmd::Close)).count(), 4);

    let out = wash_scene(&raw, wash());
    let [Paint { ink: Ink::Group(layer), opacity, .. }] = out.layers[0].paint.as_slice() else {
        panic!("clipped group")
    };
    assert_eq!(*opacity, 0.52);
    assert_eq!(layer.clip.as_deref().unwrap(), &clip);
    assert_eq!(layer.rule, FillRule::EvenOdd);
    let [Band { path: band, .. }] = bands(&out) else { panic!("one uniform colour") };
    let loops = band.cmds.iter().filter(|c| matches!(c, PathCmd::MoveTo { .. })).count();
    assert_eq!(loops, 2, "one exterior and one hole");
    let mut signed = Vec::new();
    let mut area = 0.;
    let mut first = P::ZERO;
    let mut last = P::ZERO;
    for c in &band.cmds {
        match *c {
            PathCmd::MoveTo { x, y } => {
                first = P::new(x, y);
                last = first;
                area = 0.;
            }
            PathCmd::LineTo { x, y } => {
                let next = P::new(x, y);
                area += last.perp_dot(next);
                last = next;
            }
            PathCmd::Close => {
                assert_ne!(last, first, "the closing line is implicit");
                signed.push(0.5 * (area + last.perp_dot(first)));
            }
            _ => panic!("straight rectangle sides"),
        }
    }
    assert_eq!(signed.len(), 2);
    assert!(signed[0] * signed[1] < 0.);
    assert!((signed.iter().sum::<f64>().abs() - 1200.).abs() < 1.);
}

#[test]
fn isobands_share_sublevel_light_variations_but_keep_strong_creases() {
    let make = |jump: f32| {
        let mut tris = Vec::new();
        for (x, offset) in [(0., 0.), (16., jump)] {
            for mut t in rect(x, 0., 16., 32.) {
                t.vertex_colors = t.p.map(|p| {
                    let g = offset + (1. - jump) * p.y as f32 / 32.;
                    ColorRgba::rgb(g, g, g)
                });
                tris.push(t);
            }
        }
        let mut scene = RenderedScene2D::empty((32., 32.));
        scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(tris)]));
        let out = wash_scene(&scene, wash());
        let band = &bands(&out)[2].path;
        let mut hits = Vec::new();
        let (mut first, mut prev) = (P::ZERO, P::ZERO);
        for cmd in &band.cmds {
            let next = match *cmd {
                PathCmd::MoveTo { x, y } => {
                    first = P::new(x, y);
                    prev = first;
                    continue;
                }
                PathCmd::LineTo { x, y } => P::new(x, y),
                PathCmd::Close => first,
                _ => panic!("expected straight segments"),
            };
            if prev.x == 16. {
                hits.push(prev.y);
            } else if (prev.x - 16.) * (next.x - 16.) < 0. {
                hits.push(prev.lerp(next, (16. - prev.x) / (next.x - prev.x)).y);
            }
            prev = next;
        }
        hits.sort_by(f64::total_cmp);
        hits
    };
    // The mid-level contour must have a single crossing on the shared edge.
    let soft = make(0.1);
    assert_eq!(soft, [16., 32.]);
    let hard = make(0.8);
    assert!(hard.contains(&0.) && hard.contains(&32.), "lost light step: {hard:?}");
}

fn overlay(tris: Vec<ProjectedTri2D>) -> RenderedScene2D {
    let mut raw = RenderedScene2D::empty((200., 200.));
    raw.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(tris)]));
    raw
}

fn solid(col: ColorRgba) -> Vec<ProjectedTri2D> {
    rect(0., 0., 64., 64.)
        .map(|mut t| {
            t.color = col;
            t.vertex_colors = [col; 3];
            t
        })
        .to_vec()
}

#[test]
fn both_per_facet_transmissions_survive_but_a_hidden_opaque_face_cannot_colour_the_front() {
    let stack = |a| overlay([solid(ColorRgba::new(1., 1., 1., a)), solid(ColorRgba::new(0., 0., 0., a))].concat());
    let opaque = wash_scene(&stack(1.), wash());
    assert_eq!(bands(&opaque).len(), 1);
    assert_eq!(bands(&opaque)[0].path.fill.unwrap().rgb8(), [0; 3]);
    let glass = wash_scene(&stack(0.5), wash());
    let Ink::Group(outer) = &glass.layers[0].paint[0].ink else { panic!() };
    assert_eq!(outer.items.len(), 2);
    let mut colors = vec![];
    for part in &outer.items {
        assert_eq!(part.opacity, 0.5);
        let Ink::Group(group) = &part.ink else { panic!() };
        let Ink::Bands(bs) = &group.items[0].ink else { panic!() };
        let c = bs[0].path.fill.unwrap();
        assert_eq!(c.a, 1.);
        colors.push(c.rgb8());
    }
    assert_eq!(colors, [[255; 3], [0; 3]]);
}

#[test]
fn white_constant_and_a_hundred_twenty_islands_have_one_nonempty_partition() {
    let tiles = (0..120)
        .flat_map(|i| rect(3. * (i % 12) as f64, 3. * (i / 12) as f64, 1., 1.))
        .map(|mut t| {
            t.vertex_colors = [ColorRgba::rgb(1., 1., 1.); 3];
            t
        })
        .collect();
    let mut precise = wash();
    precise.rdo = RdoProfile { max_err_pt: 0., qp_pt: 0., lambda: 0. };
    precise.min_area_pt2 = 0.;
    let mut tx = transaction(&overlay(tiles), vec![field(precise), rewrite()]);
    let views = tx.advance().unwrap().unwrap();
    assert_eq!(views.len(), 1);
    let white = views[0].band().unwrap();
    assert_eq!(white.regions.len(), 120);
    assert_eq!(white.color.rgb8(), [255; 3]);
    assert!(white.range[0] > 0.99 && white.range[1] == white.range[0]);
}

#[test]
fn dropping_a_lighter_band_removes_its_underpainting_and_clips_the_other_ink() {
    let mut tris = rect(0., 0., 32., 32.);
    for t in &mut tris {
        t.vertex_colors = t.p.map(|p| {
            let g = (p.y / 32.) as f32;
            ColorRgba::rgb(g, g, g)
        });
    }
    let mut tx = transaction(&overlay(tris.to_vec()), vec![field(wash()), rewrite(), rewrite()]);
    let views = tx.advance().unwrap().unwrap();
    let mut changes = vec![];
    for v in views.iter() {
        let edit = match v.band().unwrap().level {
            0 => Edit::Keep,
            1 => Edit::Replace {
                paths: vec![Path2DItem {
                    cmds: vec![PathCmd::MoveTo { x: 0., y: 0. }, PathCmd::LineTo { x: 32., y: 32. }],
                    stroke: Some(mathdraw_core::StrokeStyle::solid(ColorRgba::rgb(0., 0., 0.), 4.)),
                    fill: None,
                    dash_offset_pt: 0.,
                    fill_rule: FillRule::EvenOdd,
                }],
            },
            _ => Edit::Replace { paths: vec![] },
        };
        changes.push(Reply { id: v.id, edit });
    }
    let rest = tx.resume(1, changes).unwrap().unwrap();
    assert_eq!(rest.len(), 1);
    assert!(rest[0].band().unwrap().regions[0].outer.iter().all(|p| p[1] <= 8.));
    assert!(tx.resume(2, vec![Reply { id: 0, edit: Edit::Keep }]).unwrap().is_none());
    let result = tx.finish().unwrap();
    let Ink::Group(outer) = &result[0].scene.layers[0].paint[0].ink else { panic!() };
    let Ink::Group(hatch) = &outer.items[1].ink else { panic!() };
    let clip = hatch.clip.as_ref().unwrap();
    assert!(clip.iter().all(|cmd| match cmd {
        PathCmd::MoveTo { y, .. } | PathCmd::LineTo { y, .. } => (8.0..=16.).contains(y),
        PathCmd::Close => true,
        _ => false,
    }));
}

#[test]
fn auto_pca_reports_measured_variance_even_in_a_nested_overlay() {
    let mut t = rect(0., 0., 64., 64.)[0].clone();
    t.vertex_colors = [ColorRgba::rgb(1., 0., 0.), ColorRgba::rgb(0., 1., 0.), ColorRgba::rgb(0., 0., 1.)];
    let raw = overlay(vec![t]);
    let mut spec = wash();
    spec.channel = ScalarChannel::AutoPca { min_variance_ratio: 0.97 };
    let mut tx = transaction(&raw, vec![field(spec)]);
    let err = tx.advance().unwrap_err();
    assert_eq!(err.code, "SCALAR_VARIANCE_TOO_LOW");
    for phrase in ["0.97", "measured", "Overlay(0)", "operation 0"] {
        assert!(err.message.contains(phrase), "{err}");
    }
    assert!(matches!(raw.leaves().next().unwrap().ink, Ink::Triangles(_)));
}

#[test]
fn validate_the_program_even_when_empty_and_exhaust_a_byte_budget_without_a_level_cap() {
    let raw = overlay(rect(0., 0., 32., 32.).to_vec());
    let make = |spec| {
        Transform::new(vec![Occurrence { path: vec![], scene: raw.clone().into() }], vec![field(spec)], 65536, 1)
    };
    for s in [
        IsoBandSpec { bands: 0, ..wash() },
        IsoBandSpec { gamma: f64::NAN, ..wash() },
        IsoBandSpec { min_area_pt2: -1., ..wash() },
    ] {
        assert!(make(s).is_err());
    }
    let wide = IsoBandSpec { bands: 900, ..wash() };
    assert!(make(wide).unwrap().advance().unwrap().is_none());
    let mut ramp = rect(0., 0., 32., 32.);
    ramp[0].vertex_colors[1] = ColorRgba::rgb(1., 1., 1.);
    let placed = Occurrence { path: vec![], scene: overlay(ramp.to_vec()).into() };
    let mut tx =
        Transform::new(vec![placed], vec![field(IsoBandSpec { bands: usize::MAX, ..wash() })], 65536, 1).unwrap();
    assert_eq!(tx.advance().unwrap_err().code, "TRANSFORM_BUDGET_EXCEEDED");
}

#[test]
fn closing_a_gap_cannot_shave_an_existing_corner() {
    let square = vec![[0., 0.], [10., 0.], [10., 10.], [0., 10.]];
    let closed = mathdraw_core::region2::union_rings_2d(&[square], 0.5);
    assert_eq!(
        mathdraw_core::region_sign(&closed, &[[0.01, 0.01], [9.99, 9.99]]),
        [mathdraw_core::PointClass::Inside; 2]
    );
}

#[test]
fn filtering_a_small_bright_component_never_fills_its_hole() {
    // A white frame has 36 square points of ink around 64 of empty paper.
    let mut cells =
        [rect(2., 2., 1., 10.), rect(3., 2., 8., 1.), rect(3., 11., 8., 1.), rect(11., 2., 1., 10.)].concat();
    for cell in &mut cells {
        cell.vertex_colors = [ColorRgba::rgb(1., 1., 1.); 3];
    }
    cells.extend(rect(16., 0., 15., 15.));
    let mut scene = RenderedScene2D::empty((32., 16.));
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(cells)]));
    let mut spec = wash();
    spec.rdo = RdoProfile { max_err_pt: 0., qp_pt: 0., lambda: 0. };
    for threshold in [40., 120.] {
        spec.min_area_pt2 = threshold;
        let result = wash_scene(&scene, spec);
        assert_eq!(bands(&result).len(), 1, "a hole belongs to its component");
        let mut tx = transaction(&scene, vec![field(spec), rewrite()]);
        let views = tx.advance().unwrap().unwrap();
        let parts = &views[0].band().unwrap().regions;
        assert_eq!(parts.len(), 2);
        assert_eq!(parts.iter().map(|r| r.holes.len()).sum::<usize>(), 1);
    }
}
