use glam::DVec3;
use mathdraw_core::{mesh_from_field3, mesh_from_implicit_par, Field3Spec, FieldBoundaryMode, TriMesh3D};
use std::collections::HashSet;

fn grid(max: [f64; 3]) -> Field3Spec {
    Field3Spec { nx: 2, ny: 2, nz: 2, min: [0.; 3], max }
}

fn plane_bytes(sign: f64) -> Vec<u8> {
    [-sign, sign].repeat(4).into_iter().flat_map(f64::to_le_bytes).collect()
}

fn check_plane(mesh: &TriMesh3D, side: f64, sign: f64) {
    assert_eq!((mesh.vertices.len(), mesh.indices.len()), (9, 8));
    let mut area = 0.;
    for &[a, b, c] in &mesh.indices {
        let [a, b, c] = [a, b, c].map(|i| mesh.vertices[i].pos / side);
        let twice_area = (b - a).cross(c - a).dot(sign * DVec3::X);
        assert!(twice_area > 0.);
        area += twice_area * 0.5;
    }
    assert!((area - 1.0).abs() < 1e-12);
    for v in &mesh.vertices {
        assert!((v.pos.x / side - 0.5).abs() < 1e-12);
        assert!(v.normal.dot(sign * DVec3::X) > 1.0 - 1e-12);
    }
    // Every triangle is reachable by shared edges, not merely by touching a vertex.
    let mut reached = HashSet::from([0]);
    loop {
        let old = reached.len();
        for (i, t) in mesh.indices.iter().enumerate() {
            if reached.iter().any(|&j| t.iter().filter(|v| mesh.indices[j].contains(v)).count() >= 2) {
                reached.insert(i);
            }
        }
        if old == reached.len() {
            break;
        }
    }
    assert_eq!(reached.len(), mesh.indices.len());
}

#[test]
fn marching_tetra_plane_keeps_area_winding_and_connectivity_across_world_units() {
    for sign in [1.0, -1.0] {
        for side in [1.0, 1e-6, 1e-7, 1e-8, 1e-100, 1e100, 1e-200, 1e200] {
            let m = mesh_from_field3(grid([side; 3]), 0., FieldBoundaryMode::Open, &plane_bytes(sign)).unwrap();
            check_plane(&m, side, sign);
        }
    }
}

#[test]
fn implicit_meshing_uses_the_same_unit_invariant_plane_filter() {
    for side in [1.0, 1e-8] {
        let m = mesh_from_implicit_par("x", grid([side; 3]), side * 0.5, FieldBoundaryMode::Open, 2, 1).unwrap();
        check_plane(&m, side, 1.0);
    }
}

#[test]
fn no_transition_and_all_degenerate_candidates_are_distinct_errors() {
    let uniform: Vec<_> = [1f64; 8].into_iter().flat_map(f64::to_le_bytes).collect();
    let empty = mesh_from_field3(grid([1.; 3]), 0., FieldBoundaryMode::Open, &uniform).unwrap_err();
    assert_eq!(empty.code, "EMPTY_ISOSURFACE");
    // The zero plane crosses the box but its extremely skinny facets all fail the shape test.
    let thin = mesh_from_field3(grid([1., 1., 1e-18]), 0., FieldBoundaryMode::Open, &plane_bytes(1.)).unwrap_err();
    assert_eq!(thin.code, "DEGENERATE_ISOSURFACE");
    // A level contact at one corner also emits no two-dimensional facet.
    let corner: Vec<_> = [0.0f64, -1., -1., -1., -1., -1., -1., -1.].into_iter().flat_map(f64::to_le_bytes).collect();
    let contact = mesh_from_field3(grid([1.; 3]), 0., FieldBoundaryMode::Open, &corner).unwrap_err();
    assert_eq!(contact.code, "DEGENERATE_ISOSURFACE");
}

#[test]
fn scaled_box_caps_close_the_same_half_volume() {
    for side in [1.0, 1e-8, 1e-100, 1e100] {
        let m = mesh_from_field3(grid([side; 3]), 0., FieldBoundaryMode::CapBox, &plane_bytes(1.)).unwrap();
        assert!(mathdraw_core::is_watertight_mesh(&m));
        let volume: f64 = m
            .indices
            .iter()
            .map(|t| {
                let [a, b, c] = t.map(|i| m.vertices[i].pos / side);
                a.dot(b.cross(c)) / 6.0
            })
            .sum();
        assert!((volume - 0.5).abs() < 1e-12);
    }
}

#[test]
fn unrepresentable_cell_spacing_fails_before_generating_facets() {
    let overflow = Field3Spec { min: [-f64::MAX; 3], max: [f64::MAX; 3], ..grid([1.; 3]) };
    let underflow = Field3Spec { nx: 3, ..grid([f64::from_bits(1), 1., 1.]) };
    for spec in [overflow, underflow] {
        let err = mathdraw_core::validate_field3_spec(spec, 0.).unwrap_err();
        assert_eq!(err.code, "INVALID_FIELD");
    }
}
