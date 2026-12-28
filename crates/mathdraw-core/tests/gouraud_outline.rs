//! Check the actual colour supplied to partially covered PDF pixels.
use glam::DVec2 as P;
use mathdraw_core::{
    clip_contour::{GouraudMesh, GouraudPaint, GouraudRegion},
    scene::ProjectedTri2D as Tri,
    ColorRgba,
};

const WINDOW: [P; 2] = [P::splat(-100.), P::splat(100.)];

fn grey(value: f32) -> ColorRgba {
    ColorRgba::rgb(value, value, value)
}

fn with_support(tris: Vec<Tri>) -> Vec<Tri> {
    let mesh = GouraudMesh::new(tris, WINDOW).unwrap();
    mesh.support.into_iter().chain(mesh.tris).collect()
}

// The last covering triangle supplies the interpolated shading sample.
fn sample(tris: &[Tri], q: P) -> f64 {
    for tri in tris.iter().rev() {
        let [a, b, c] = tri.p;
        let area = (b - a).perp_dot(c - a);
        let u = (q - a).perp_dot(c - a) / area;
        let v = (b - a).perp_dot(q - a) / area;
        if u >= 0. && v >= 0. && u + v <= 1. {
            let [i, j, k] = tri.vertex_colors.map(|c| f64::from(c.r));
            return (1. - u - v) * i + u * j + v * k;
        }
    }
    panic!("no shading at {q:?}");
}

#[test]
fn coverage_is_defined_at_low_zoom_even_when_a_pixel_spans_both_sides_of_a_fold() {
    // At 1/8 px per point the centre can be 4 pt past a covered edge.
    // A narrow channel still needs colour even when both banks constrain it.
    let p = P::new;
    let faces = vec![
        Tri::from_display([p(0., 0.), p(20., 0.), p(10., 8.)], [grey(0.5); 3]),
        Tri::from_display([p(0., -3.), p(20., -3.), p(10., -10.)], [grey(0.5); 3]),
    ];
    let tris = with_support(faces);
    for q in [p(9., -1.5), p(10., 11.9), p(-3.5, 0.), p(23.5, -3.)] {
        assert!((sample(&tris, q) - 0.5).abs() < 0.001, "uncovered pixel at {q}");
    }
}

#[test]
fn sampling_a_small_ring_covers_the_window_without_filling_its_hole() {
    let p = P::new;
    let corners = |r: f64| [p(-r, -r), p(r, -r), p(r, r), p(-r, r)];
    let (outer, inner) = (corners(3.), corners(1.));
    let mut tris = Vec::new();
    for i in 0..4 {
        let j = (i + 1) % 4;
        for points in [[outer[i], outer[j], inner[i]], [inner[j], outer[j], inner[i]]] {
            let colors = points.map(|v| grey(if v.abs().max_element() > 2. { 0.2 } else { 0.8 }));
            tris.push(Tri::from_display(points, colors));
        }
    }
    let layers = mathdraw_core::clip_contour::gouraud_layers(&tris, false, WINDOW, usize::MAX).unwrap();
    let layer = &layers[0];
    assert_eq!(layer.clip.len(), 2, "the hole must survive independently of the sampling domain");
    assert_eq!(layer.regions.len(), 1);
    let GouraudPaint::Mesh(mesh) = &layer.regions[0].paint else { panic!("missing gradient") };
    for q in corners(99.) {
        assert!((sample(&mesh.support, q) - 0.2).abs() < 0.001);
    }
    assert!((sample(&mesh.support, P::ZERO) - 0.8).abs() < 0.001);
    let area: f64 = mesh
        .support
        .iter()
        .map(|tri| {
            let [a, b, c] = tri.p;
            (b - a).perp_dot(c - a).abs() * 0.5
        })
        .sum();
    assert!((area - (WINDOW[1] - WINDOW[0]).element_product()).abs() < 0.001);
}

#[test]
fn a_gentle_rim_uses_the_original_domain_vertices() {
    let p = [P::new(-20., -10.), P::new(20., -10.), P::new(0., 10.)];
    let tri = Tri::from_display(p, [grey(0.4), grey(0.5), grey(0.6)]);
    let mesh = GouraudMesh::new(vec![tri], WINDOW).unwrap();
    // Three interior rim vertices and the four corners triangulate the
    // window in eight faces. A gentle extension needs no extra samples.
    assert_eq!(mesh.support.len(), 8);
    for (i, expected) in [0.4, 0.5, 0.6].into_iter().enumerate() {
        assert!((sample(&mesh.support, p[i]) - expected).abs() < 0.001);
    }
    assert!((sample(&mesh.support, P::new(0., -10.01)) - 0.45).abs() < 0.001);
    for q in [P::splat(-99.), P::splat(99.), P::new(99., -99.), P::new(-99., 99.)] {
        assert!(sample(&mesh.support, q).is_finite());
    }
}

#[test]
fn an_oblique_edge_covers_the_pixel_centre_near_a_sharp_turn() {
    // The clip can contain a corner of a pixel whose centre is outside
    // the face. Check both ends of the same edge under a full rotation.
    for degrees in 0..360 {
        let normal = P::from_angle(f64::from(degrees).to_radians());
        let tangent = normal.perp();
        let face = Tri::from_display([-10. * tangent, 10. * tangent, -6. * normal], [grey(0.5); 3]);
        let tris = with_support(vec![face]);
        for x in [-8., 8.] {
            let p = x * tangent + 0.32 * normal;
            assert!((sample(&tris, p) - 0.5).abs() < 0.001, "{degrees} degrees, {x}");
        }
    }
}

#[test]
fn grazing_contact_does_not_transfer_colour_across_a_vertex() {
    // The two surfaces share a point only. Every incident edge still owns its colour.
    let tris = vec![
        Tri::from_display([P::ZERO, P::X, P::Y], [grey(0.); 3]),
        Tri::from_display([P::ZERO, -P::X, -P::Y], [grey(1.); 3]),
    ];
    let tris = with_support(tris);
    assert!(sample(&tris, P::new(0.1, -0.005)) < 0.01);
    assert!(sample(&tris, P::new(-0.1, 0.005)) > 0.99);
}

#[test]
fn narrow_opening_preserves_both_nearby_rim_colours() {
    // Two opposing edges are closer than one pixel. Check both
    // sides so neither path order can hide an incorrect colour overwrite.
    let p = P::new;
    let tris = vec![
        Tri::from_display([p(0., 0.), p(4., 0.), p(2., 2.)], [grey(0.); 3]),
        Tri::from_display([p(0., -0.12), p(4., -0.12), p(2., -2.)], [grey(1.); 3]),
    ];
    let tris = with_support(tris);
    assert!(sample(&tris, p(1.5, -0.01)) < 0.01);
    assert!(sample(&tris, p(1.5, -0.11)) > 0.99);
}

#[test]
fn straight_rim_keeps_a_highlight_between_two_dark_ends() {
    let p = P::new;
    let tris = vec![
        Tri::from_display([P::ZERO, P::X, P::Y], [grey(0.), grey(1.), grey(0.)]),
        Tri::from_display([P::X, p(2., 0.), P::Y], [grey(1.), grey(0.), grey(0.)]),
    ];
    let tris = with_support(tris);
    for x in [0.95, 1.05] {
        assert!(sample(&tris, p(x, -0.005)) > 0.9, "lost highlight near {x}");
    }
}

fn band(lo: f64, hi: f64, luma: f32) -> [Tri; 2] {
    let p = P::new;
    let (a, b, c, d) = (p(0., lo), p(8., lo), p(8., hi), p(0., hi));
    [[a, b, c], [a, c, d]].map(|v| Tri::from_display(v, [grey(luma); 3]))
}

fn mesh_tris(region: &GouraudRegion) -> impl Iterator<Item = &Tri> {
    let GouraudPaint::Mesh(mesh) = &region.paint else { panic!("lost gradient") };
    mesh.tris.iter()
}

#[test]
fn separated_fans_share_local_paints_without_reordering_their_seams() {
    // All wedges at a hub disagree in colour. The middle fan requires
    // three paints. The two outer fans have a choice for the second one.
    let mut faces = Vec::new();
    for x in [-70., 0., 70.] {
        let hub = P::splat(x);
        let rim = [P::new(-4., -2.), P::new(4., -2.), P::new(0., 4.)];
        for i in 0..if x == 0. { 3 } else { 2 } {
            let points = [hub, hub + rim[i], hub + rim[(i + 1) % 3]];
            faces.push(Tri::from_display(points, [grey(i as f32 / 3.), grey(0.5), grey(0.8)]));
        }
    }
    let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false, WINDOW, usize::MAX).unwrap();
    assert_eq!(layers.len(), 1);
    let paints = &layers[0].regions;
    assert_eq!(paints.len(), 3);
    for &x in &[-70., 0., 70.] {
        let order: Vec<_> =
            paints.iter().flat_map(mesh_tris).filter(|t| t.p[0] == P::splat(x)).map(|t| t.vertex_colors[0].r).collect();
        let expected = [0., 1. / 3., 2. / 3.];
        assert_eq!(order, expected[..if x == 0. { 3 } else { 2 }]);
    }
    // No local clip should span the gap between the two outer fans.
    for region in &paints[1..] {
        let xs = region.clip.iter().flat_map(|ring| &ring.points).map(|p| p.x);
        let hi = xs.clone().reduce(f64::max).unwrap();
        let lo = xs.reduce(f64::min).unwrap();
        assert!(hi - lo < 80., "unnecessary full-width clip: {lo} to {hi}");
    }
}

#[test]
fn distant_patches_use_local_clips_but_keep_the_complete_sampling_window() {
    // A single backing surface is visible between two small foreground patches.
    // Each patch alone has the same neighbour, so a conflict graph alone can
    // assign both to one gradient spanning most of the page.
    let window = [P::ZERO, P::splat(640.)];
    let p = P::new;
    let make = |lo: f64, width: f64, v: f32| {
        let a = P::splat(lo);
        let b = a + p(width, 0.);
        let c = a + P::splat(width);
        let d = a + p(0., width);
        [[a, b, c], [a, c, d]].map(|tri| {
            let colors = tri.map(|q| grey(v + ((q.x - lo) / width) as f32 * 0.1));
            Tri::from_display(tri, colors)
        })
    };
    let tris = [make(10., 620., 0.), make(20., 10., 0.3), make(600., 10., 0.7)].concat();
    let layers = mathdraw_core::clip_contour::gouraud_layers(&tris, false, window, usize::MAX).unwrap();
    assert_eq!(layers.len(), 1);
    let regions = &layers[0].regions;
    assert_eq!(regions.len(), 3, "distant patches would shade the entire gap");
    assert_eq!(mesh_tris(&regions[0]).count(), 2);
    assert!(regions[0].clip.is_empty());
    for (x, expected) in [(25., 0.35), (605., 0.75)] {
        let region = regions[1..].iter().find(|r| covers(r, P::splat(x))).unwrap();
        assert_eq!(region.clip.len(), 1);
        assert!(region.clip[0].points.iter().all(|v| (v.x - x).abs() < 6.));
        let GouraudPaint::Mesh(mesh) = &region.paint else { panic!("missing gradient") };
        assert_eq!(mesh.tris.len(), 2, "a source field was split or duplicated");
        assert!((sample(&mesh.tris, P::splat(x)) - expected).abs() < 0.001);
        for q in [P::splat(1.), P::splat(639.)] {
            assert!(sample(&mesh.support, q).is_finite());
        }
    }
}

#[test]
fn a_thin_intervening_facet_cannot_bring_the_light_rim_into_the_dark_field() {
    // The two outside bands have no common edge. Without a clearance
    // constraint they get the same paint slot and exchange rim samples.
    let mut bands = [band(-2., -0.1, 1.), band(-0.1, 0., 0.3), band(0., 2., 0.)].concat();
    for tri in &mut bands {
        for (c, p) in tri.vertex_colors.iter_mut().zip(tri.p) {
            c.g = p.x as f32 / 8.;
        }
    }
    for faces in [bands.clone(), bands.into_iter().rev().collect()] {
        let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false, WINDOW, usize::MAX).unwrap();
        assert_eq!(layers.len(), 1);
        let dark = layers[0].regions.iter().find(|m| mesh_tris(m).any(|t| t.vertex_colors[0].r == 0.)).unwrap();
        assert!(mesh_tris(dark).all(|t| t.vertex_colors[0].r == 0.), "unrelated colours have intersecting support");
        let support = with_support(mesh_tris(dark).cloned().collect());
        assert!(sample(&support, P::new(4., -0.2)) < 0.01);
    }
}

#[test]
fn occlusion_fragments_share_one_original_affine_field() {
    let p = P::new;
    let base = Tri::from_display([p(0., 0.), p(100., 0.), p(0., 100.)], [grey(0.), grey(0.5), grey(0.25)]);
    let mut fields = vec![base.clone()];
    for n in 1..18 {
        let x = 5. * f64::from(n);
        fields.push(Tri::from_display([p(x, -2.), p(x + 2., -2.), p(x, 102.)], [grey(1.), grey(0.9), grey(0.8)]));
    }
    let layers = mathdraw_core::clip_contour::gouraud_layers(&fields, false, WINDOW, usize::MAX).unwrap();
    let ink: Vec<_> = layers[0].regions.iter().flat_map(mesh_tris).collect();
    assert_eq!(ink.len(), fields.len(), "coverage cuts must not tessellate the original ink");
    let field = ink.into_iter().find(|t| t.p == base.p).unwrap();
    assert_eq!(field.vertex_colors.map(|c| c.r), base.vertex_colors.map(|c| c.r));
}

#[test]
fn a_uniform_disc_needs_one_fill_and_preserves_every_boundary_knot() {
    let n = 128;
    let point = |i: usize| P::from_angle(std::f64::consts::TAU * (i % n) as f64 / n as f64);
    let tris = (0..n).map(|i| Tri::from_display([P::ZERO, 5. * point(i), 5. * point(i + 1)], [grey(0.5); 3])).collect();
    let mesh = GouraudMesh::new(tris, WINDOW).unwrap();
    assert_eq!(mesh.clip.len(), 1);
    assert_eq!(mesh.clip[0].points.len(), n);
    assert_eq!(mesh.tris.len(), n);
    let layers = mathdraw_core::clip_contour::gouraud_layers(&mesh.tris, false, WINDOW, usize::MAX).unwrap();
    assert_eq!(layers[0].regions.len(), 1);
    assert!(matches!(layers[0].regions[0].paint, GouraudPaint::Solid([128, 128, 128])));
    assert_eq!(layers[0].clip[0].points.len(), n);
    let support = mesh.support;
    for i in 0..n {
        for q in [point(i), point(i).midpoint(point(i + 1))] {
            assert!((sample(&support, 5.05 * q) - 0.5).abs() < 0.001);
        }
    }
}

#[test]
fn a_constant_rim_keeps_every_edge_it_shares_with_the_surface() {
    // An oblique constant-colour edge is split by the surface tessellation.
    // Using a single chord on the rim can leave an unpainted device pixel.
    let corners = [P::ZERO, P::new(10., 10.), P::new(0., 20.), P::new(-10., 10.)];
    let point = |i: usize| corners[i / 2 % 4];
    let ring: Vec<_> = (0..8).map(|i| point(i).midpoint(point(i + 1))).collect();
    let fill = [grey(0.5), grey(0.5), grey(0.8)];
    let edges = ring.iter().copied().zip(ring.iter().copied().cycle().skip(1));
    let faces = edges.clone().map(|(p, q)| Tri::from_display([p, q, P::new(0., 10.)], fill)).collect();
    let mesh = GouraudMesh::new(faces, WINDOW).unwrap();
    let rim = mesh.support;
    for (p, q) in edges {
        assert!(rim.iter().any(|tri| tri.p.contains(&p) && tri.p.contains(&q)), "missing {p} to {q}");
    }
}

#[test]
fn rim_and_mesh_use_identical_positions_after_the_outline_union() {
    let p = [P::new(0.2432, 0.1017), P::new(73.115, 48.876), P::new(67.9175, 58.3218)];
    let tri = Tri::from_display(p, [grey(0.9), grey(0.7), grey(0.5)]);
    let mesh = GouraudMesh::new(vec![tri], WINDOW).unwrap();
    let rim = mesh.support;
    for v in p {
        assert!(rim.iter().any(|tri| tri.p.contains(&v)), "the outline moved {v} before encoding");
    }
}

#[test]
fn nearby_islands_of_one_solid_colour_share_their_paint() {
    // The islands are closer than a bleed width. The support of either
    // island still supplies exactly the colour needed by the other.
    let faces: Vec<_> = (0..12)
        .flat_map(|i| {
            let lo = f64::from(i) / 32.;
            band(lo, lo + 1. / 64., 0.25)
        })
        .collect();
    let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, true, WINDOW, usize::MAX).unwrap();
    assert_eq!(layers.len(), 1);
    assert_eq!(layers[0].clip.len(), 12);
    assert_eq!(layers[0].regions.len(), 1);
    assert!(matches!(layers[0].regions[0].paint, GouraudPaint::Solid([64, 64, 64])));
}

#[test]
fn split_edges_do_not_cut_holes_into_a_continuous_surface() {
    let p = P::new;
    let [a, b, c, d] = [p(0.7, 0.2), p(90.1, 2.8), p(83.4, 39.7), p(4.3, 60.2)];
    let tri = |x, y, z| Tri::from_display([x, y, z], [grey(0.5); 3]);
    // One side of AC has been cut by a fold. Its neighbour is still whole.
    let mut tris = vec![tri(a, b, c)];
    let stops = [0., 0.15, 0.29, 0.38, 0.71, 0.89, 1.].map(|w| a.lerp(c, w));
    tris.extend(stops.windows(2).map(|w| tri(w[0], w[1], d)));
    let mesh = GouraudMesh::new(tris, WINDOW).unwrap();
    assert_eq!(mesh.clip.len(), 1, "internal edges produced false holes");
    assert_eq!(mesh.clip[0].points.len(), 4);
    for t in &mesh.support {
        for &k in &stops[1..stops.len() - 1] {
            assert!(!t.p.contains(&k), "internal split leaked into the boundary");
        }
    }
}

#[test]
fn a_hidden_diagonal_needs_no_new_rim_on_either_side() {
    let p = P::new;
    let [a, b, c, d] = [p(0., 0.), p(20., 0.), p(20., 20.), p(0., 20.)];
    let ink = |points: [P; 3]| Tri::from_display(points, points.map(|q| grey(q.x as f32 / 20.)));
    let [u, v, w, x] = [p(-2., -3.), p(23., 22.), p(22., 23.), p(-3., -2.)];
    let faces = [
        ink([a, b, c]),
        ink([a, c, d]),
        Tri::from_display([u, v, w], [grey(0.7); 3]),
        Tri::from_display([u, w, x], [grey(0.7); 3]),
    ];
    let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false, WINDOW, usize::MAX).unwrap();
    let GouraudPaint::Mesh(mesh) = &layers[0].regions[0].paint else { panic!("missing gradient") };
    assert_eq!(mesh.tris.len(), 2, "a cover must not break up the underlying colour field");
    assert_eq!(mesh.clip.len(), 1);
    assert_eq!(mesh.clip[0].points.len(), 4);
    assert!(mesh.clip[0].points.iter().all(|p| [a, b, c, d].contains(p)));
}

fn covers(region: &GouraudRegion, p: P) -> bool {
    let mut inside = false;
    for ring in &region.clip {
        for (&a, &b) in ring.points.iter().zip(ring.points.iter().cycle().skip(1)) {
            if (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) {
                inside = !inside;
            }
        }
    }
    inside
}

fn adjoining_facets(split: f64) -> Vec<GouraudRegion> {
    // The panel is exposed above and below the two rows. Its colour
    // must never appear in a partial pixel between the two rows.
    let mut faces = band(-2., 2., 0.02).to_vec();
    for t in &mut faces {
        for (p, c) in t.p.iter().zip(&mut t.vertex_colors) {
            c.g = p.x as f32 / 8.;
        }
    }
    faces.extend(band(-1., 0., 0.5));
    for (x0, x1, luma) in [(0., split, 0.25), (split, 8., 0.75)] {
        let mut section = band(0., 1., luma);
        for p in section.iter_mut().flat_map(|t| &mut t.p) {
            p.x = x0 + p.x * (x1 - x0) / 8.;
        }
        faces.extend(section);
    }
    mathdraw_core::clip_contour::gouraud_layers(&faces, false, WINDOW, usize::MAX).unwrap().remove(0).regions
}

fn solid(regions: &[GouraudRegion], level: u8) -> &GouraudRegion {
    regions.iter().find(|r| matches!(r.paint, GouraudPaint::Solid(c) if c == [level; 3])).unwrap()
}

#[test]
fn two_foreground_colours_share_one_antialiased_boundary() {
    let regions = adjoining_facets(2.);
    let under = solid(&regions, 128);
    let over = solid(&regions, 191);
    for y in [-0.1, 0.1] {
        let p = P::new(5., y);
        assert!(covers(under, p), "unrelated backing exposed at {p}");
        assert_eq!(covers(over, p), y > 0., "wrong edge at {p}");
    }
}

#[test]
fn a_junction_changes_the_owner_along_a_single_edge() {
    let regions = adjoining_facets(5.);
    let lower = solid(&regions, 128);
    // On one side the upper-left paint is already present. On the
    // other, the lower paint must extend under the upper-right paint.
    assert!(!covers(lower, P::new(3., 0.1)), "overpainted the earlier region");
    assert!(covers(lower, P::new(6., 0.1)), "missed the later neighbour");
    assert!(!covers(lower, P::new(6., -1.1)), "overpainted the panel");
}
