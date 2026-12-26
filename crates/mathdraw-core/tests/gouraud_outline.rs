//! Check the actual colour supplied to partially covered PDF pixels.
use glam::DVec2 as P;
use mathdraw_core::{clip_contour::GouraudMesh, scene::ProjectedTri2D as Tri, ColorRgba};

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

#[test]
fn a_thin_intervening_facet_cannot_bring_the_light_rim_into_the_dark_field() {
    // The two outside bands have no common edge. Without a clearance
    // constraint they get the same paint slot and exchange rim samples.
    let bands = [band(-2., -0.1, 1.), band(-0.1, 0., 0.3), band(0., 2., 0.)].concat();
    for faces in [bands.clone(), bands.into_iter().rev().collect()] {
        let layers = mathdraw_core::clip_contour::gouraud_layers(&faces, false).unwrap();
        assert_eq!(layers.len(), 1);
        let dark = layers[0].regions.iter().find(|m| m.tris.iter().any(|t| t.vertex_colors[0].r == 0.)).unwrap();
        assert!(dark.tris.iter().all(|t| t.vertex_colors[0].r == 0.), "unrelated colours have intersecting support");
        let support = with_support(dark.tris.clone());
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
        fields.push(Tri::from_display([p(x, -2.), p(x + 2., -2.), p(x, 102.)], [grey(1.); 3]));
    }
    let layers = mathdraw_core::clip_contour::gouraud_layers(&fields, false).unwrap();
    let ink: Vec<_> = layers[0].regions.iter().flat_map(|r| r.tris.iter()).collect();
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
