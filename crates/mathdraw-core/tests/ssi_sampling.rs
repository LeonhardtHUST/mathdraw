use glam::DVec3;
use mathdraw_core::{intersect_implicit_surfaces, sample_implicit_intersection, Expr, SsiSamplingOutcome, SsiSpec};

const SPHERE: &str = "(x-0.375)^2+(y-0.375)^2+(z-0.375)^2-(1/32)^2";
const PLANE: &str = "z-0.375";

fn unit_box(grid_res: usize) -> SsiSpec {
    SsiSpec { bbox_min: DVec3::ZERO, bbox_max: DVec3::ONE, grid_res, tol: 1e-8, ..SsiSpec::default() }
}

#[test]
fn coarse_grid_misses_a_regular_circle_visible_on_a_finer_grid() {
    // The exact intersection is a circle of radius 1/32 centered between coarse lattice samples.
    let coarse = intersect_implicit_surfaces(SPHERE, PLANE, &[], unit_box(4)).unwrap();
    let fine = intersect_implicit_surfaces(SPHERE, PLANE, &[], unit_box(32)).unwrap();
    let (f, g) = (Expr::parse_implicit(SPHERE).unwrap(), Expr::parse_implicit(PLANE).unwrap());
    let sample = |res| sample_implicit_intersection(&f, &g, &[], unit_box(res)).unwrap();
    let a = sample(4);
    let b = sample(32);
    assert_eq!(a.branches, coarse);
    assert_eq!(b.branches, fine);
    assert_eq!(a.outcome(), SsiSamplingOutcome::SampledNone);
    assert_eq!(b.outcome(), SsiSamplingOutcome::BranchesDetected);
    assert_eq!((a.spec.grid_res, b.spec.grid_res), (4, 32));
    assert_eq!(a.seed_count, 0);
    assert!(b.seed_count > 0);
    assert_eq!(a.max_vertex_residual, None);
    assert!(b.max_vertex_residual.unwrap() < 1e-6);
    for p in fine.iter().flatten() {
        assert!((p.z - 0.375).abs() < 1e-6);
        assert!(((p - DVec3::splat(0.375)).length() - 1. / 32.).abs() < 1e-6);
    }
}

#[test]
fn seeds_without_resolved_branches_are_still_sampled_none() {
    let (f, g) = (Expr::parse_implicit("x-0.5").unwrap(), Expr::parse_implicit("y-0.5").unwrap());
    let cfg = SsiSpec { max_trace_steps: 1, ..unit_box(4) };
    let report = sample_implicit_intersection(&f, &g, &[], cfg).unwrap();
    assert!(report.seed_count > 0);
    assert_eq!(report.spec.max_trace_steps, 1);
    assert_eq!(report.outcome(), SsiSamplingOutcome::SampledNone);
    assert_eq!(report.max_vertex_residual, None);
}
