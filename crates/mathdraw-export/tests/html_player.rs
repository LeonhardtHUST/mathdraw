use glam::DVec2;
use mathdraw_core::scene::RenderedScene2D;
use mathdraw_core::{ColorRgba, Overlay2DLayer, OverlayNode, ProjectedRaster2D, StampContent, StampedAsset2D};
use mathdraw_export::display_list::ResolvedPage;
use mathdraw_export::{write_self_contained_html_from_reader, ExportPolicy, MdvaSpec, MdvaWriter, ViewportPanel};
use std::io::Cursor;
use std::path::Path;
use std::process::{Command, Stdio};

fn raster(rgb: [u8; 3], x: f64) -> OverlayNode {
    OverlayNode::Stamp(StampedAsset2D {
        rect: [x, 10.0, 20.0, 20.0],
        content: StampContent::Raster(Box::new(ProjectedRaster2D {
            width: 1,
            height: 1,
            rgb: rgb.to_vec().into(),
            alpha: vec![255].into(),
            bbox_min: DVec2::new(x, 10.0),
            bbox_max: DVec2::new(x + 20.0, 30.0),
            clip_rings: vec![],
            interpolate: false,
        })),
    })
}

#[test]
fn player_reports_incomplete_before_drawing_if_a_png_fails() {
    let mut scene = RenderedScene2D::empty((64.0, 48.0));
    scene.push_overlay(Overlay2DLayer::from_nodes(vec![raster([255, 0, 0], 4.0), raster([0, 0, 255], 36.0)]));
    let vp = ViewportPanel { offset_x_pt: 0.0, offset_y_pt: 0.0, scene: &scene };
    let page =
        ResolvedPage { width_pt: 64.0, height_pt: 48.0, background: ColorRgba::rgb(1.0, 1.0, 1.0), panels: &[vp] };
    let spec = MdvaSpec {
        expected_frames: 1,
        export_policy: ExportPolicy::PreserveAssets,
        compress_frames: false,
        gop_size: 0,
        ..Default::default()
    };
    let mut writer = MdvaWriter::new(Cursor::new(Vec::new()), spec).unwrap();
    writer.push_frame(0, &page).unwrap();
    let (data, report) = writer.finish().unwrap();
    assert_eq!(report.unique_rasters, 2);
    let mut node = Command::new("node")
        .arg(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/html_player.js"))
        .stdin(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("node for player regression");
    let stdin = node.stdin.take().unwrap();
    write_self_contained_html_from_reader(data.into_inner().as_slice(), stdin, "Raster playback test").unwrap();
    let output = node.wait_with_output().unwrap();
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
}
