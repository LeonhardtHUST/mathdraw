//! Structural checks on the SVG consumed by document readers.
use glam::DVec2 as P;
use mathdraw_core::{
    ColorRgba, FillRule, Overlay2DLayer, OverlayNode, Path2DItem, PathCmd, ProjectedTri2D, RenderedScene2D,
};
use mathdraw_export::{write_vector_svg, ViewportPanel};

const RED: ColorRgba = ColorRgba::rgb(1., 0., 0.);
const BLUE: ColorRgba = ColorRgba::rgb(0., 0., 1.);

fn tri(p: [[f64; 2]; 3], color: ColorRgba) -> ProjectedTri2D {
    ProjectedTri2D::from_display(p.map(P::from_array), [color; 3])
}

fn draw(nodes: Vec<OverlayNode>) -> String {
    draw_with(nodes, Default::default())
}
fn draw_with(nodes: Vec<OverlayNode>, spec: mathdraw_export::SvgSpec) -> String {
    let mut scene = RenderedScene2D::empty((200., 200.));
    scene.push_overlay(Overlay2DLayer::from_nodes(nodes));
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene }];
    write_vector_svg(200., 200., &panels, spec).expect("SVG export")
}

#[test]
fn a_jointly_hidden_face_disappears_but_a_visible_corner_keeps_its_source() {
    let cover =
        [tri([[10., 10.], [100., 100.], [100., 10.]], BLUE), tri([[10., 10.], [100., 100.], [10., 100.]], BLUE)];
    for (x, visible) in [(80., false), (100.01, true)] {
        let mut tris = vec![tri([[20., 25.], [x, 30.], [45., 70.]], RED)];
        tris.extend_from_slice(&cover);
        let svg = draw(vec![OverlayNode::TriBatch(tris)]);
        assert_eq!(svg.contains("#ff0000"), visible);
        assert!(svg.contains("#0000ff"));
    }
}

#[test]
fn zero_area_fills_are_removed_without_cutting_out_thin_alpha_facets() {
    let c = RED.with_alpha(0.6);
    let thin = tri([[1., 1.], [1., 1.01], [100., 1.]], c);
    let flat = tri([[1., 1.], [1., 1.004], [100., 1.]], c);
    let svg = draw(vec![OverlayNode::TriBatch(vec![thin.clone(), flat, thin])]);
    assert_eq!(svg.matches("<path ").count(), 2);
    assert!(svg.contains(r#"fill-opacity="0.6""#));
}

#[test]
fn a_uniform_strip_stores_its_boundary_without_the_triangulation() {
    let mut tris = Vec::new();
    for i in 0..120 {
        let x = f64::from(i);
        tris.push(tri([[x, 0.], [x + 1., 0.], [x, 1.]], RED));
        tris.push(tri([[x, 1.], [x + 1., 1.], [x + 1., 0.]], RED));
    }
    let svg = draw(vec![OverlayNode::TriBatch(tris)]);
    let path = svg.split_once("<path ").unwrap().1.split_once("/>").unwrap().0;
    assert!(path.len() < 80, "strip uses {} bytes", path.len());
    assert!(path.contains("#ff0000"));
}

fn tile(x: f64, ink: ColorRgba) -> OverlayNode {
    let cmds = vec![
        PathCmd::MoveTo { x, y: 10. },
        PathCmd::LineTo { x: x + 2., y: 10. },
        PathCmd::LineTo { x: x + 2., y: 12. },
        PathCmd::LineTo { x, y: 12. },
        PathCmd::Close,
    ];
    OverlayNode::Path(Path2DItem {
        cmds,
        fill_rule: FillRule::NonZero,
        fill: Some(ink),
        stroke: None,
        dash_offset_pt: 0.,
    })
}

#[test]
fn opaque_tiles_share_paint_without_compositing_alpha_twice_into_one_shape() {
    let svg = draw((0..100).map(|i| tile(i as f64, RED)).collect());
    assert_eq!(svg.matches("<path ").count(), 1);
    let glass = BLUE.with_alpha(0.5);
    let svg = draw(vec![tile(0., glass), tile(1., glass)]);
    assert_eq!(svg.matches("<path ").count(), 2);
}

#[test]
fn disjoint_paints_can_share_a_path_but_crossings_keep_their_order() {
    let face = |x, c| tri([[x, 0.], [x + 25., 0.], [x, 45.]], c);
    for (x, expected) in [(140., 2), (20., 3)] {
        let tris = vec![face(0., RED), face(10., BLUE), face(x, RED)];
        let svg = draw(vec![OverlayNode::TriBatch(tris)]);
        assert_eq!(svg.matches(r##" fill="#"##).count() - 1, expected);
        if expected == 3 {
            let (_, rest) = svg.split_once("#ff0000").unwrap();
            assert!(rest.split_once("#0000ff").unwrap().1.contains("#ff0000"));
        }
    }
}

#[test]
fn repeated_letters_share_outlines_across_sizes_but_keep_each_placement_and_ink() {
    use mathdraw_core::text::{shape_text, TextSpec};
    use mathdraw_core::StampedAsset2D;
    use std::sync::Arc;

    let stamp = |size, y, ink| {
        let spec = TextSpec { font: Default::default(), shaping: Default::default(), size_pt: size };
        let run = Arc::new(shape_text(&spec, "B B B").unwrap());
        let glyphs = run.asset(ink);
        OverlayNode::Stamp(StampedAsset2D::from_asset(&glyphs, [10., y, 4. * size, size], None))
    };
    let svg = draw(vec![stamp(18., 20., RED), stamp(24., 60., BLUE)]);
    assert_eq!(svg.matches("<path ").count(), 1);
    assert_eq!(svg.matches("<use ").count(), 6);
    assert!(svg.contains("#ff0000") && svg.contains("#0000ff"));
    assert!(!svg.contains("<text"));
}

#[test]
fn opaque_batches_share_coverage_until_a_paint_boundary() {
    let p = [[10., 10.], [100., 10.], [10., 100.]];
    let back = || OverlayNode::TriBatch(vec![tri(p, RED)]);
    let front = || OverlayNode::TriBatch(vec![tri(p, BLUE)]);
    let adjacent = draw(vec![back(), front()]);
    assert!(!adjacent.contains("#ff0000"));
    let split = draw(vec![back(), tile(5., BLUE.with_alpha(0.25)), front()]);
    assert!(split.contains("#ff0000"));
}

#[test]
fn per_facet_alpha_survives_mixed_opaque_and_translucent_batches() {
    let p = [[10., 10.], [100., 10.], [10., 100.]];
    let blue = tri(p, BLUE.with_alpha(0.25));
    let svg = draw(vec![OverlayNode::TriBatch(vec![tri(p, RED), blue.clone(), blue])]);
    assert!(svg.contains("#ff0000"));
    assert_eq!(svg.matches(r#"fill-opacity="0.25""#).count(), 1);
    assert_eq!(svg.matches("<path ").count(), 3);
}

#[test]
fn coverage_exhaustion_returns_the_scene_budget_before_emitting_a_page() {
    let mut scene = RenderedScene2D::empty((100., 100.));
    scene.layers[0].tuning.max_visibility_memory_bytes = 64 * 1024;
    let t = tri([[0., 0.], [10., 10.], [0., 10.]], BLUE);
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(vec![t; 1024])]));
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene }];
    let result = write_vector_svg(100., 100., &panels, Default::default());
    assert!(matches!(
        result,
        Err(mathdraw_core::RenderError::VisibilityBudgetExceeded { active_faces: 1024, budget_bytes: 65536, .. })
    ));
}

#[test]
fn adjacent_colors_on_a_sheet_reuse_their_own_coverage_without_rasterization() {
    let a = tri([[0., 0.], [100., 0.], [0., 100.]], RED);
    let b = tri([[0., 100.], [100., 0.], [100., 100.]], BLUE);
    let svg = draw(vec![OverlayNode::TriBatch(vec![a, b])]);
    assert!(!svg.contains("<image") && !svg.contains("<filter"));
    assert_eq!(svg.matches("#ff0000").count(), 1);
    assert_eq!(svg.matches("#0000ff").count(), 1);
    assert!(svg.contains("<use ") && svg.contains("crispEdges"));
}

#[test]
fn a_multicolour_patch_has_one_exterior_clip_around_both_coverage_passes() {
    let a = tri([[0., 0.], [80., 0.], [0., 50.]], RED);
    let b = tri([[0., 50.], [80., 0.], [80., 50.]], BLUE);
    let svg = draw(vec![OverlayNode::TriBatch(vec![a, b])]);
    let clip = svg.split_once("<clipPath id=\"c").unwrap().1;
    let (outline, content) = clip.split_once("</clipPath>").unwrap();
    let d = outline.split_once(" d=\"").unwrap().1.split('"').next().unwrap();
    assert_eq!(d.matches('m').count(), 1, "the diagonal is not a clip edge");
    assert_eq!(d.matches(['h', 'v']).count(), 3);
    let (_, group) = content.split_once("isolation:isolate").unwrap();
    assert!(group.contains("crispEdges") && group.contains("<use "));
}

#[test]
fn a_hole_survives_half_edge_cancellation() {
    let corners = |r: f64| [[-r, -r], [r, -r], [r, r], [-r, r]].map(|[x, y]| [x + 50., y + 50.]);
    let (outer, inner) = (corners(20.), corners(10.));
    let mut tris = Vec::new();
    for i in 0..4 {
        let j = (i + 1) % 4;
        tris.push(tri([outer[i], outer[j], inner[i]], RED));
        tris.push(tri([inner[i], inner[j], outer[j]], RED));
    }
    let svg = draw(vec![OverlayNode::TriBatch(tris)]);
    let d = svg.split_once("<path d=\"").unwrap().1.split('"').next().unwrap();
    assert_eq!(d.matches('m').count(), 2);
    assert_eq!(d.matches('z').count(), 2);
    assert!(d.contains('h') && d.contains('v'));
}

#[test]
fn overlapping_glass_shares_ink_but_each_face_is_composited_in_order() {
    let glass = RED.with_alpha(0.5);
    let t = tri([[30., 10.], [60., 10.], [50., 40.]], glass);
    let blue = tri([[30., 10.], [60., 10.], [50., 40.]], BLUE.with_alpha(0.5));
    let svg = draw(vec![OverlayNode::TriBatch(vec![t.clone(), t.clone(), blue, t])]);
    let (before, after) = svg.split_once("#0000ff").unwrap();
    assert_eq!(before.matches("#ff0000").count(), 1);
    assert_eq!(after.matches("#ff0000").count(), 1);
    assert_eq!(svg.matches("<path ").count(), 4);
    assert!(!svg.contains("crispEdges"));
}

#[test]
fn an_overlay_cannot_bypass_the_panel_budget_in_pdf() {
    let mut scene = RenderedScene2D::empty((100., 100.));
    scene.layers[0].tuning.max_visibility_memory_bytes = 64 * 1024;
    let t = tri([[0., 0.], [10., 10.], [0., 10.]], BLUE);
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![OverlayNode::TriBatch(vec![t; 1024])]));
    let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene }];
    let result = mathdraw_export::write_vector_pdf(100., 100., &panels, mathdraw_export::PdfTextMode::PdfOutlines);
    assert!(matches!(result, Err(mathdraw_export::PdfError(_, message)) if message.contains("budget=65536")));
}

#[test]
fn sharing_pen_attributes_keeps_stroke_caps_dash_phases_and_independent_alpha() {
    use mathdraw_core::StrokeStyle;
    let line = |x: f64, width, offset| {
        OverlayNode::Path(Path2DItem {
            cmds: vec![PathCmd::MoveTo { x, y: 2. }, PathCmd::LineTo { x: x + 10., y: 12. }],
            fill: None,
            stroke: Some(StrokeStyle::dashed(RED.with_alpha(0.4), width, 4., 6.)),
            fill_rule: FillRule::NonZero,
            dash_offset_pt: offset,
        })
    };
    let svg = draw(vec![line(10., 1., 1.), line(11., 1., 1.), line(12., 1., 3.)]);
    assert_eq!(svg.matches("stroke-dasharray=").count(), 2);
    assert_eq!(svg.matches("stroke-dashoffset=").count(), 2);
    assert_eq!(svg.matches(r#"stroke-opacity="0.4""#).count(), 2);
    assert_eq!(svg.matches("<path ").count(), 3);
    assert!(!svg.contains(r#"<g opacity="#));
    let svg = draw(vec![line(10., 0., 1.), line(11., 0., 1.)]);
    assert_eq!(svg.split("/>").filter(|p| p.contains("<path ") && p.contains("vector-effect=")).count(), 2);
}

#[test]
fn glass_merges_shared_edges_without_losing_any_overlapping_coats() {
    let glass = RED.with_alpha(0.56);
    let mut strip = Vec::new();
    for i in 0..120 {
        let x = f64::from(i);
        strip.push(tri([[x, 0.], [x + 1., 0.], [x, 1.]], glass));
        strip.push(tri([[x, 1.], [x + 1., 1.], [x + 1., 0.]], glass));
    }
    let svg = draw(vec![OverlayNode::TriBatch([strip.clone(), strip].concat())]);
    assert_eq!(svg.matches("<path ").count(), 2);
    assert_eq!(svg.matches('z').count(), 2);
    assert!(svg.contains(r#"fill-opacity="0.56""#));
    assert!(!svg.contains("crispEdges"));
}

#[test]
fn partial_overlap_must_keep_the_order_even_across_two_batches() {
    let glass = RED.with_alpha(0.4);
    let face = |x, c| tri([[x, 0.], [x + 25., 0.], [x, 45.]], c);
    let svg = draw(vec![
        OverlayNode::TriBatch(vec![face(0., glass), face(10., BLUE.with_alpha(0.4))]),
        OverlayNode::TriBatch(vec![face(20., glass), face(100., glass)]),
    ]);
    let (behind, above) = svg.split_once("#0000ff").unwrap();
    assert!(behind.contains("#ff0000"));
    assert!(above.contains("#ff0000"));
    assert_eq!(svg.matches("<path ").count(), 3);
    assert_eq!(svg.matches(r#"fill-opacity="0.4""#).count(), 1);
}

#[test]
fn a_depth_cut_never_relights_the_original_facet_in_svg() {
    let color = |r, g, b| ColorRgba::new(r, g, b, 0.5);
    let facet = ProjectedTri2D::from_display(
        [P::ZERO, P::X * 100., P::Y * 100.],
        [color(1., 0., 0.), color(0., 1., 0.), color(0., 0., 1.)],
    );
    let front = tri([[0., 0.], [45., 0.], [0., 45.]], RED.with_alpha(0.5));
    let split = mathdraw_core::scene::facet_layers(&[facet, front], 1 << 20).unwrap();
    assert_eq!(split.len(), 2);
    let fragments: Vec<_> = split.into_iter().flatten().collect();
    assert!(fragments.len() > 2);
    assert!(fragments.iter().any(|t| t.vertex_colors.iter().any(|c| c.r > 0. && c.r < 1.)));
    let svg = draw(vec![OverlayNode::TriBatch(fragments)]);
    assert!(svg.contains("#555555") && svg.contains("#ff0000"), "{svg}");
    // The nearer red sliver also shares a rank with the uncovered grey.
    assert!(svg.split_once("#ff0000").unwrap().0.contains("#555555"));
    assert_eq!(svg.matches("<path ").count(), 3);
}

#[test]
fn bounded_animation_paint_joins_nearby_colours_only_when_requested() {
    let shades = [ColorRgba::rgb(124. / 255., 0., 0.), ColorRgba::rgb(126. / 255., 0., 0.)];
    let nodes = vec![OverlayNode::TriBatch(vec![
        tri([[0., 0.], [50., 0.], [0., 50.]], shades[0]),
        tri([[50., 50.], [50., 0.], [0., 50.]], shades[1]),
    ])];
    let page = draw(nodes.clone());
    assert!(page.contains("#7c0000") && page.contains("#7e0000"));
    let frame = draw_with(nodes, mathdraw_export::SvgSpec::new(0., 2).unwrap());
    assert_eq!(frame.matches("<path ").count(), 1);
    assert!(frame.contains("#7d0000"));
}
