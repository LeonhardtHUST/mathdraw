//! Check the actual colour supplied to partially covered PDF pixels.
use glam::DVec2 as P;
use mathdraw_core::{
    clip_contour::{GouraudMesh, GouraudPaint, GouraudRegion},
    scene::ProjectedTri2D as Tri,
    ColorRgba,
};

fn grey(value: f32) -> ColorRgba {
    ColorRgba::rgb(value, value, value)
}

fn with_support(tris: Vec<Tri>) -> Vec<Tri> {
    let mesh = GouraudMesh::new(tris).unwrap();
    mesh.rim.iter().flat_map(|edge| edge.strip(P::splat(edge.width))).chain(mesh.tris).collect()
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
    // Two opposing edges are closer than the support width. Check both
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
    let GouraudPaint::Mesh(meshes) = &region.paint else { panic!("lost gradient") };
    meshes.iter().flat_map(|m| &m.tris)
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
        let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false).unwrap();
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
    let layers = mathdraw_core::clip_contour::gouraud_layers(&fields, false).unwrap();
    let ink: Vec<_> = layers[0].regions.iter().flat_map(mesh_tris).collect();
    assert_eq!(ink.len(), fields.len(), "coverage cuts must not tessellate the original ink");
    let field = ink.into_iter().find(|t| t.p == base.p).unwrap();
    assert_eq!(field.vertex_colors.map(|c| c.r), base.vertex_colors.map(|c| c.r));
}

#[test]
fn constant_rim_compacts_without_moving_clip_or_uncovering_the_arc() {
    let n = 128;
    let point = |i: usize| P::from_angle(std::f64::consts::TAU * (i % n) as f64 / n as f64);
    let tris = (0..n).map(|i| Tri::from_display([P::ZERO, 5. * point(i), 5. * point(i + 1)], [grey(0.5); 3])).collect();
    let mesh = GouraudMesh::new(tris).unwrap();
    assert_eq!(mesh.clip.len(), 1);
    assert_eq!(mesh.clip[0].points.len(), n);
    assert_eq!(mesh.tris.len(), n);
    assert!(mesh.rim.len() < n / 2, "one support per input edge on a uniform arc");
    let support: Vec<_> = mesh.rim.iter().flat_map(|r| r.strip(P::splat(r.width))).collect();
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
    let mesh = GouraudMesh::new(faces).unwrap();
    let rim: Vec<_> = mesh.rim.iter().flat_map(|r| r.strip(P::splat(r.width))).collect();
    for (p, q) in edges {
        assert!(rim.iter().any(|tri| tri.p.contains(&p) && tri.p.contains(&q)), "missing {p} to {q}");
    }
}

#[test]
fn rim_and_mesh_use_identical_positions_after_the_outline_union() {
    let p = [P::new(0.2432, 0.1017), P::new(73.115, 48.876), P::new(67.9175, 58.3218)];
    let tri = Tri::from_display(p, [grey(0.9), grey(0.7), grey(0.5)]);
    let mesh = GouraudMesh::new(vec![tri]).unwrap();
    let rim: Vec<_> = mesh.rim.iter().flat_map(|edge| edge.strip(P::splat(edge.width))).collect();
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
    let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, true).unwrap();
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
    let mesh = GouraudMesh::new(tris).unwrap();
    assert_eq!(mesh.clip.len(), 1, "internal edges produced false holes");
    assert_eq!(mesh.clip[0].points.len(), 4);
    assert_eq!(mesh.rim.len(), 4);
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
    let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false).unwrap();
    let GouraudPaint::Mesh(meshes) = &layers[0].regions[0].paint else { panic!("missing gradient") };
    assert_eq!(meshes.len(), 1, "a cover must not break up the underlying colour field");
    assert_eq!(meshes[0].tris.len(), 2);
    assert_eq!(meshes[0].rim.len(), 4);
}
