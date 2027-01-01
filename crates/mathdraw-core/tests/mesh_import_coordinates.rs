//! Check physical and display import policies against the same OBJ coordinates.
use mathdraw_core::{parse_obj_bytes, MeshImportSpec};

#[test]
fn independent_obj_imports_preserve_assembly_frame_only_without_normalization() {
    let board = b"v 10 0 0\nv 110 0 0\nv 10 100 0\nf 1 2 3\n";
    let part = b"v 60 40 0\nv 70 40 0\nv 60 50 0\nf 1 2 3\n";
    let physical = MeshImportSpec::default();
    assert!(!physical.normalize_unit);
    let display = MeshImportSpec { normalize_unit: true, ..physical };
    let bounds = |bytes: &[u8], opts| parse_obj_bytes(bytes, opts).unwrap().bounding_box();
    assert_eq!(bounds(board, physical), ([10., 0., 0.], [110., 100., 0.]));
    assert_eq!(bounds(part, physical), ([60., 40., 0.], [70., 50., 0.]));
    let unit = ([-1., -1., 0.], [1., 1., 0.]);
    assert_eq!(bounds(board, display), unit);
    assert_eq!(bounds(part, display), unit);
}
