use glam::DVec3;
use mathdraw_core::surface::GridSurface;

fn patch(u: (f64, f64), v: (f64, f64)) -> GridSurface {
    // P(s,t)=(s,t,s*t); the center u sample is a shared cell boundary.
    let points = [0., 1.].into_iter().flat_map(|t| [0., 0.5, 1.].into_iter().map(move |s| [s, t, s * t])).collect();
    GridSurface::new(3, 2, u, v, points, vec![[0., 0., 1.]; 6], false)
}

#[test]
fn rescaling_or_reversing_parameters_preserves_points_and_transforms_partials() {
    for (ur, vr) in [((0., 1e-13), (0., 1.)), ((1e-13, 0.), (-4., 2.)), ((-2., 6.), (1e-14, -1e-14))] {
        let g = patch(ur, vr);
        for (s, t) in [(0., 0.), (0.25, 0.75), (0.5, 0.25), (1., 1.), (1.5, 0.5)] {
            let (u, v) = (ur.0 + s * (ur.1 - ur.0), vr.0 + t * (vr.1 - vr.0));
            let s = s.clamp(0., 1.);
            let (a, n) = g.eval_bilinear(u, v).unwrap();
            let (b, du, dv) = g.eval_bilinear_partials(u, v).unwrap();
            assert_eq!(a, b);
            assert!(a.distance(DVec3::new(s, t, s * t)) < 1e-14);
            assert_eq!(n, DVec3::Z);
            assert!((du * (ur.1 - ur.0)).distance(DVec3::new(1., 0., t)) < 1e-14);
            assert!((dv * (vr.1 - vr.0)).distance(DVec3::new(0., 1., s)) < 1e-14);
        }
    }
}

#[test]
fn degenerate_nonfinite_domains_and_queries_do_not_fabricate_positions() {
    for (range, u) in [((2., 2.), 2.), ((0., f64::INFINITY), 1.), ((-f64::MAX, f64::MAX), 0.), ((0., 1.), f64::NAN)] {
        let g = patch(range, (0., 1.));
        assert!(g.eval_bilinear(u, 0.5).is_none());
        assert!(g.eval_bilinear_partials(u, 0.5).is_none());
    }
}
