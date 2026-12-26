//! A compact colour field must respect holes, paint order and explicit masks.
use glam::DVec2 as P;
use mathdraw_core::{ColorRgba, FillRule, Overlay2DLayer, OverlayNode, PathCmd, ProjectedTri2D, RenderedScene2D};
use mathdraw_export::{
    transform_scene, BoxTransformSpec, IsoBandSpec, RasterPolicy, RdoProfile, ScalarChannel, TriVectorizeMode,
};

fn wash() -> BoxTransformSpec {
    BoxTransformSpec {
        tri_mode: TriVectorizeMode::IsoBands(IsoBandSpec {
            bands: 4,
            gamma: 1.,
            channel: ScalarChannel::Luminance,
            min_area_pt2: 0.5,
            rdo: RdoProfile { max_err_pt: 0.65, qp_pt: 0.5, lambda: 0.035 },
        }),
        stroke_rdo: None,
        poly_rdo: None,
        raster_policy: RasterPolicy::Keep,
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
    raw.overlays_2d.push(Overlay2DLayer {
        nodes: vec![OverlayNode::TriBatch(tris)],
        clip_cmds: Some(clip.clone()),
        clip_rule: FillRule::EvenOdd,
        opacity: 0.52,
    });
    let mut precise = wash();
    let TriVectorizeMode::IsoBands(iso) = &mut precise.tri_mode else { unreachable!() };
    iso.rdo.qp_pt = 0.;
    let separate = transform_scene(&raw, &precise).unwrap();
    let [OverlayNode::Path(original)] = separate.overlays_2d[0].nodes.as_slice() else { panic!("one band") };
    assert_eq!(original.cmds.iter().filter(|c| matches!(c, PathCmd::Close)).count(), 4);

    let out = transform_scene(&raw, &wash()).unwrap();
    let layer = &out.overlays_2d[0];
    assert_eq!(layer.opacity, 0.52);
    assert_eq!(serde_json::to_vec(layer.clip_cmds.as_ref().unwrap()).unwrap(), serde_json::to_vec(&clip).unwrap());
    assert_eq!(layer.clip_rule, FillRule::EvenOdd);
    let [OverlayNode::Path(band)] = layer.nodes.as_slice() else { panic!("one uniform colour") };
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
        scene.overlays_2d.push(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(tris)]));
        let out = transform_scene(&scene, &wash()).unwrap();
        let OverlayNode::Path(band) = &out.overlays_2d[0].nodes[2] else { panic!("middle band") };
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
