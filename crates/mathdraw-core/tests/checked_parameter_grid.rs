use mathdraw_core::{ParamSurfaceGrid, TriMesh3D};

#[test]
fn checked_native_grid_rejects_malformed_samples_but_accepts_an_empty_normal_array() {
    let g = ParamSurfaceGrid {
        u_count: 2,
        v_count: 2,
        u_range: (1e-13, 0.),
        v_range: (0., 1.),
        points: vec![[0., 0., 0.], [1., 0., 0.], [0., 1., 0.], [1., 1., 0.]],
        normals: vec![],
        u_periodic: false,
        v_periodic: false,
    };
    let mut short = g.clone();
    short.points.pop();
    assert!(TriMesh3D::try_from_param_grid(short).is_err());
    let mut missing_normal = g.clone();
    missing_normal.normals = vec![[0., 0., 1.]; 3];
    assert!(TriMesh3D::try_from_param_grid(missing_normal).is_err());
    assert!(TriMesh3D::try_from_param_grid(ParamSurfaceGrid {
        u_count: 3,
        u_range: (0., f64::from_bits(1)),
        points: vec![[0.; 3]; 6],
        ..g.clone()
    })
    .is_err());
    // A complete but collapsed surface is different from a malformed payload.
    let collapsed = TriMesh3D::try_from_param_grid(ParamSurfaceGrid { points: vec![[0.; 3]; 4], ..g.clone() }).unwrap();
    assert!(collapsed.indices.is_empty());
    let mesh = TriMesh3D::try_from_param_grid(g).unwrap();
    assert_eq!((mesh.vertices.len(), mesh.indices.len()), (4, 2));
    assert!(mesh.vertices.iter().all(|v| v.normal == glam::DVec3::Z));
}
