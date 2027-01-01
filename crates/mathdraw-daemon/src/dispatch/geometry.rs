use crate::cache::{hash_serde, DaemonCache, OpCacheKey};
use crate::protocol::{EngineError, RpcResponse};
use glam::{DMat4, DVec3};
use mathdraw_core::{
    build_cone, build_loft, build_polyhedron, build_revolve_with, ConeSpec, CylinderSpec, GeomHandle, GeomInput,
    ParamSurfaceGrid, PrimitiveSpec, RevolveSpec, SphereSpec, TriMesh3D,
};
use std::collections::HashSet;

fn build_primitive_mesh(spec: &PrimitiveSpec) -> Result<TriMesh3D, EngineError> {
    match spec {
        PrimitiveSpec::Cylinder { center, radius, z_min, z_max, u_segs, v_segs, capped } => {
            if !center.iter().all(|v| v.is_finite())
                || !radius.is_finite()
                || *radius <= 0.0
                || !z_min.is_finite()
                || !z_max.is_finite()
                || z_max <= z_min
            {
                return Err(EngineError::new("SOLIDS_ERROR", "invalid cylinder dimensions"));
            }
            Ok(TriMesh3D::cylinder(CylinderSpec {
                center: DVec3::from_array(*center),
                radius: *radius,
                z_min: *z_min,
                z_max: *z_max,
                u_segs: *u_segs,
                v_segs: *v_segs,
                capped: *capped,
            }))
        }
        PrimitiveSpec::Sphere { center, radius, u_segs, v_segs } => {
            if !center.iter().all(|v| v.is_finite()) || !radius.is_finite() || *radius <= 0.0 {
                return Err(EngineError::new("SOLIDS_ERROR", "invalid sphere center or radius"));
            }
            Ok(TriMesh3D::sphere(SphereSpec {
                center: DVec3::from_array(*center),
                radius: *radius,
                u_segs: *u_segs,
                v_segs: *v_segs,
            }))
        }
        PrimitiveSpec::Cone { center, r_bottom, r_top, height, u_segs, v_segs, capped, apex_eps_ratio } => {
            let cone_spec = ConeSpec {
                center: DVec3::from_array(*center),
                r_bottom: *r_bottom,
                r_top: *r_top,
                height: *height,
                u_segs: *u_segs,
                v_segs: *v_segs,
                capped: *capped,
                apex_eps_ratio: *apex_eps_ratio,
            };
            if !cone_spec.is_valid() {
                return Err(EngineError::new("SOLIDS_ERROR", "invalid cone dimensions or apex ratio"));
            }
            Ok(build_cone(cone_spec))
        }
    }
}

/// Resolves a GeomInput into a cached handle and its content hash.
pub(super) fn resolve_geom_input(
    input: &GeomInput,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> Result<(GeomHandle, u64), EngineError> {
    match input {
        GeomInput::Handle(h) => {
            let hash = cache
                .content_hash_of(*h)
                .ok_or_else(|| EngineError::new("INVALID_HANDLE", format!("unknown handle {}", h.0)))?;
            cache.pin_handle(*h, pins);
            Ok((*h, hash))
        }
        GeomInput::Inline(spec) => {
            let p_hash = hash_serde(spec);
            let key = OpCacheKey { op_name: "primitive", input_hashes: Vec::new(), params_hash: p_hash };
            if let Some(cached) = cache.lookup_op(&key, pins) {
                return Ok((cached[0], p_hash));
            }
            let mesh = build_primitive_mesh(spec)?;
            let h = cache.insert_mesh(mesh, p_hash, pins);
            cache.insert_op_result(key, vec![h]);
            Ok((h, p_hash))
        }
    }
}

pub(super) fn register_primitive(
    spec: PrimitiveSpec,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    match resolve_geom_input(&GeomInput::Inline(spec), cache, pins) {
        Ok((handle, _)) => RpcResponse::Handle { handle },
        Err(error) => RpcResponse::Err { error },
    }
}

pub(super) fn register_param_surface(
    grid: ParamSurfaceGrid,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let checked = match grid.validate() {
        Ok(value) => value,
        Err(msg) => return RpcResponse::Err { error: EngineError::new("INVALID_GRID", msg) },
    };
    let grid = checked.grid();
    let params_hash = hash_serde(&(
        grid.u_count,
        grid.v_count,
        grid.u_range,
        grid.v_range,
        &grid.points,
        &grid.normals,
        grid.u_periodic,
        grid.v_periodic,
    ));
    let key = OpCacheKey { op_name: "param_surface", input_hashes: Vec::new(), params_hash };
    if let Some(cached) = cache.lookup_op(&key, pins) {
        return RpcResponse::Handle { handle: cached[0] };
    }
    let mesh = checked.into_mesh();
    let handle = cache.insert_mesh(mesh, params_hash, pins);
    cache.insert_op_result(key, vec![handle]);
    RpcResponse::Handle { handle }
}

pub(super) fn transform_mesh(
    target: &GeomInput,
    matrix: [f64; 16],
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let (h, h_hash) = match resolve_geom_input(target, cache, pins) {
        Ok(v) => v,
        Err(error) => return RpcResponse::Err { error },
    };
    let key = OpCacheKey { op_name: "transform_mesh", input_hashes: vec![h_hash], params_hash: hash_serde(&matrix) };
    if let Some(cached) = cache.lookup_op(&key, pins) {
        return RpcResponse::Handle { handle: cached[0] };
    }
    let Some(base) = cache.get_mesh(h) else {
        return RpcResponse::Err { error: EngineError::new("INVALID_HANDLE", "missing target mesh for transform") };
    };
    let mat = DMat4::from_cols_array(&matrix);
    if !mat.inverse().is_finite() || mat.row(3) != glam::DVec4::W {
        return RpcResponse::Err {
            error: EngineError::new("INVALID_TRANSFORM", "expected an invertible affine matrix"),
        };
    }
    let transformed = match base.transform_affine(mat) {
        Ok(m) => m,
        Err(err) => return RpcResponse::Err { error: EngineError::new("INVALID_TRANSFORM", err.to_string()) },
    };
    let ch = hash_serde(&(h_hash, matrix));
    let handle = cache.insert_mesh(transformed, ch, pins);
    cache.insert_op_result(key, vec![handle]);
    RpcResponse::Handle { handle }
}

pub(super) fn cache_mesh_with_key(
    op_name: &'static str,
    input_hashes: Vec<u64>,
    params_hash: u64,
    build_fn: impl FnOnce(&DaemonCache) -> Result<TriMesh3D, String>,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let key = OpCacheKey { op_name, input_hashes, params_hash };
    if let Some(handles) = cache.lookup_op(&key, pins) {
        if let Some(&h) = handles.first() {
            return RpcResponse::Handle { handle: h };
        }
    }
    match build_fn(cache) {
        Ok(mesh) => {
            let content_hash = hash_serde(&(op_name, &key.input_hashes, params_hash));
            let h = cache.insert_mesh(mesh, content_hash, pins);
            cache.insert_op_result(key, vec![h]);
            RpcResponse::Handle { handle: h }
        }
        Err(msg) => RpcResponse::Err { error: EngineError::new("SOLIDS_ERROR", msg) },
    }
}

pub(super) fn register_loft(
    sections: &[Vec<[f64; 3]>],
    u_segs: usize,
    v_subdivs: usize,
    closed_u: bool,
    smooth_v: bool,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let params_hash = hash_serde(&(sections, u_segs, v_subdivs, closed_u, smooth_v));
    cache_mesh_with_key(
        "RegisterLoft",
        Vec::new(),
        params_hash,
        |_| {
            let secs: Vec<Vec<DVec3>> =
                sections.iter().map(|s| s.iter().map(|&p| DVec3::from_array(p)).collect()).collect();
            build_loft(&secs, u_segs, v_subdivs, closed_u, smooth_v)
        },
        cache,
        pins,
    )
}

pub(super) fn register_revolve(
    profile_rz: &[[f64; 2]],
    angle_range: (f64, f64),
    u_segs: usize,
    opts: RevolveSpec,
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let params_hash = hash_serde(&(profile_rz, angle_range, u_segs, opts));
    cache_mesh_with_key(
        "RegisterRevolve",
        Vec::new(),
        params_hash,
        |_| {
            let prof: Vec<(f64, f64)> = profile_rz.iter().map(|p| (p[0], p[1])).collect();
            build_revolve_with(&prof, angle_range, u_segs, opts)
        },
        cache,
        pins,
    )
}

pub(super) fn build_instanced_mesh(
    target: &GeomInput,
    instances: &[([f64; 16], Option<[f32; 3]>)],
    cache: &mut DaemonCache,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let (h_in, hash_in) = match resolve_geom_input(target, cache, pins) {
        Ok(v) => v,
        Err(e) => return RpcResponse::Err { error: e },
    };
    for (index, (mat_arr, _)) in instances.iter().enumerate() {
        if let Err(err) = mathdraw_core::AffinePlacement::from_mat4(DMat4::from_cols_array(mat_arr)) {
            return RpcResponse::Err {
                error: EngineError::new("INVALID_TRANSFORM", format!("instance {index} transform failed: {err}")),
            };
        }
    }
    let params_hash = hash_serde(&instances);
    let key = OpCacheKey { op_name: "BuildInstancedMesh", input_hashes: vec![hash_in], params_hash };
    if let Some(handles) = cache.lookup_op(&key, pins) {
        return RpcResponse::Handle { handle: handles[0] };
    }
    let Some(proto) = cache.peek_mesh(h_in) else {
        return RpcResponse::Err { error: EngineError::new("INVALID_HANDLE", "invalid mesh handle") };
    };
    let mesh = match mathdraw_core::build_instanced_mesh(proto, instances) {
        Ok(m) => m,
        Err(err) => return RpcResponse::Err { error: EngineError::new("INVALID_TRANSFORM", err.to_string()) },
    };
    let handle = cache.insert_mesh(mesh, params_hash, pins);
    cache.insert_op_result(key, vec![handle]);
    RpcResponse::Handle { handle }
}

pub(super) fn bounding_box(target: &GeomInput, cache: &mut DaemonCache, pins: &mut HashSet<GeomHandle>) -> RpcResponse {
    let (h_in, _) = match resolve_geom_input(target, cache, pins) {
        Ok(v) => v,
        Err(e) => return RpcResponse::Err { error: e },
    };
    let Some(mesh) = cache.get_mesh(h_in) else {
        return RpcResponse::Err { error: EngineError::new("INVALID_HANDLE", "target mesh not found") };
    };
    let (min, max) = mesh.bounding_box();
    RpcResponse::BBox { min, max }
}

pub(super) fn register_polyhedron_concurrent(
    vertices: &[[f64; 3]],
    faces: &[Vec<usize>],
    cache: &std::sync::Mutex<DaemonCache>,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let params_hash = hash_serde(&(vertices, faces));
    let key = OpCacheKey { op_name: "RegisterPolyhedron", input_hashes: Vec::new(), params_hash };
    if let Some(handles) = cache.lock().unwrap().lookup_op(&key, pins) {
        if let Some(&h) = handles.first() {
            return RpcResponse::Handle { handle: h };
        }
    }
    let verts: Vec<DVec3> = vertices.iter().map(|&p| DVec3::from_array(p)).collect();
    let mesh = match build_polyhedron(&verts, faces) {
        Ok(m) => m,
        Err(msg) => return RpcResponse::Err { error: EngineError::new("SOLIDS_ERROR", msg) },
    };
    let content_hash = hash_serde(&("RegisterPolyhedron", &key.input_hashes, params_hash));
    let mut guard = cache.lock().unwrap();
    let h = guard.insert_mesh(mesh, content_hash, pins);
    guard.insert_op_result(key, vec![h]);
    RpcResponse::Handle { handle: h }
}

pub(super) fn update_mesh_vertices_concurrent(
    target: &GeomInput,
    positions: &[[f64; 3]],
    vertex_colors: Option<&[[f32; 3]]>,
    cache: &std::sync::Mutex<DaemonCache>,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let params_hash = hash_serde(&(positions, vertex_colors));
    let (base, hash_in, key) = {
        let mut guard = cache.lock().unwrap();
        let (h_in, hash_in) = match resolve_geom_input(target, &mut guard, pins) {
            Ok(v) => v,
            Err(e) => return RpcResponse::Err { error: e },
        };
        let key = OpCacheKey { op_name: "UpdateMeshVertices", input_hashes: vec![hash_in], params_hash };
        if let Some(handles) = guard.lookup_op(&key, pins) {
            return RpcResponse::Handle { handle: handles[0] };
        }
        let Some(base) = guard.mesh_arc(h_in) else {
            return RpcResponse::Err { error: EngineError::new("INVALID_HANDLE", "invalid mesh handle") };
        };
        (base, hash_in, key)
    };
    let pts: Vec<DVec3> = positions.iter().map(|&p| DVec3::from_array(p)).collect();
    let updated = match base.with_updated_vertices(&pts, vertex_colors) {
        Ok(m) => m,
        Err((code, msg)) => return RpcResponse::Err { error: EngineError::new(code, msg) },
    };
    let content_hash = hash_serde(&("UpdateMeshVertices", hash_in, params_hash));
    let mut guard = cache.lock().unwrap();
    let handle = guard.insert_mesh(updated, content_hash, pins);
    guard.insert_op_result(key, vec![handle]);
    RpcResponse::Handle { handle }
}

pub(super) fn set_vertex_colors(
    target: &GeomInput,
    colors: Vec<[f32; 3]>,
    cache: &std::sync::Mutex<DaemonCache>,
    pins: &mut HashSet<GeomHandle>,
) -> RpcResponse {
    let params_hash = hash_serde(&colors);
    let (base, hash_in, key) = {
        let mut guard = cache.lock().unwrap();
        let (h_in, hash_in) = match resolve_geom_input(target, &mut guard, pins) {
            Ok(v) => v,
            Err(e) => return RpcResponse::Err { error: e },
        };
        let Some(base) = guard.mesh_arc(h_in) else {
            return RpcResponse::Err { error: EngineError::new("INVALID_HANDLE", "invalid mesh handle") };
        };
        if base.vertices.len() != colors.len() {
            return RpcResponse::Err {
                error: EngineError::new(
                    "VERTEX_COLOR_LENGTH_MISMATCH",
                    format!("expected {} vertex colors, got {}", base.vertices.len(), colors.len()),
                ),
            };
        }
        let key = OpCacheKey { op_name: "SetVertexColors", input_hashes: vec![hash_in], params_hash };
        if let Some(handles) = guard.lookup_op(&key, pins) {
            return RpcResponse::Handle { handle: handles[0] };
        }
        (base, hash_in, key)
    };
    let colored = base.with_vertex_colors(colors);
    let content_hash = hash_serde(&("SetVertexColors", hash_in, params_hash));
    let mut guard = cache.lock().unwrap();
    let handle = guard.insert_mesh(colored, content_hash, pins);
    guard.insert_op_result(key, vec![handle]);
    RpcResponse::Handle { handle }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vertex_color_length_mismatch_returns_specific_code() {
        let cache = std::sync::Mutex::new(DaemonCache::new(Default::default()));
        let mut pins = HashSet::new();
        let spec = PrimitiveSpec::Sphere { center: [0.; 3], radius: 1., u_segs: 6, v_segs: 3 };
        let resp = set_vertex_colors(&GeomInput::Inline(spec), vec![[1.0, 0.0, 0.0]], &cache, &mut pins);
        assert!(matches!(resp, RpcResponse::Err { error } if error.code == "VERTEX_COLOR_LENGTH_MISMATCH"));
    }

    #[test]
    fn rejects_degenerate_sphere_and_cylinder_primitives() {
        let bad_sphere_zero = PrimitiveSpec::Sphere { center: [0.0; 3], radius: 0.0, u_segs: 16, v_segs: 8 };
        let bad_sphere_nan = PrimitiveSpec::Sphere { center: [0.0; 3], radius: f64::NAN, u_segs: 16, v_segs: 8 };
        let bad_cyl_z = PrimitiveSpec::Cylinder {
            center: [0.0; 3],
            radius: 1.0,
            z_min: 1.0,
            z_max: 1.0,
            u_segs: 16,
            v_segs: 4,
            capped: true,
        };
        assert_eq!(build_primitive_mesh(&bad_sphere_zero).unwrap_err().code, "SOLIDS_ERROR");
        assert_eq!(build_primitive_mesh(&bad_sphere_nan).unwrap_err().code, "SOLIDS_ERROR");
        assert_eq!(build_primitive_mesh(&bad_cyl_z).unwrap_err().code, "SOLIDS_ERROR");
    }
}

#[cfg(test)]
mod grid_registration_tests {
    use super::*;

    fn square() -> ParamSurfaceGrid {
        ParamSurfaceGrid {
            u_count: 2,
            v_count: 2,
            u_range: (0.0, 1.0),
            v_range: (1.0, 0.0),
            points: vec![[0., 0., 0.], [1., 0., 0.], [0., 1., 0.], [1., 1., 0.]],
            normals: Vec::new(),
            u_periodic: false,
            v_periodic: false,
        }
    }

    #[test]
    fn invalid_parameter_grids_return_errors_without_cache_or_lease_changes() {
        let mut bad = vec![square(); 9];
        bad[0].points.pop();
        bad[1].points.push([0.; 3]);
        bad[2].normals = vec![[0.; 3]; 3];
        bad[3].points[0][1] = f64::INFINITY;
        bad[4].normals = vec![[0., f64::NAN, 0.]; 4];
        bad[5].u_range = (0., 0.);
        bad[6].v_range = (-f64::MAX, f64::MAX);
        bad[7].u_count = usize::MAX;
        bad[8].v_count = 1;

        let mut cache = DaemonCache::new(Default::default());
        let mut pins = HashSet::new();
        for grid in bad {
            let resp = register_param_surface(grid, &mut cache, &mut pins);
            assert!(matches!(resp,RpcResponse::Err { error } if error.code == "INVALID_GRID"));
            assert!(pins.is_empty());
            assert_eq!(cache.total_bytes(), 0);
        }
        let RpcResponse::Handle { handle } = register_param_surface(square(), &mut cache, &mut pins) else {
            panic!("a complete descending V range with derived normals must register");
        };
        let mesh = cache.get_mesh(handle).unwrap();
        assert_eq!((mesh.vertices.len(), mesh.indices.len()), (4, 2));
    }
}
