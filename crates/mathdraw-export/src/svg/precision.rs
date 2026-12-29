//! An error budget is applied to the shared mesh before computing paint order.
//! Text, independent strokes, clips and the viewport keep their native grid.
use super::{mesh::area, path::MESH_GRID, Rgb, SvgViewport};
use glam::I64Vec2 as Point;
use mathdraw_core::{scene::VisibilityWorkspace, Ink, PaintIter, PanelLayer, RenderError};
use serde::{Deserialize, Deserializer, Serialize};

/// Additional mesh displacement in pt and maximum change per RGB8 component.
#[derive(Clone, Copy, Debug, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SvgSpec {
    #[serde(deserialize_with = "mesh_error")]
    mesh_error_pt: f64,
    color_error: u8,
}

fn mesh_error<'de, D: Deserializer<'de>>(d: D) -> Result<f64, D::Error> {
    let error = f64::deserialize(d)?;
    SvgSpec::new(error, 0).map(|s| s.mesh_error_pt).map_err(serde::de::Error::custom)
}

impl SvgSpec {
    pub fn new(mesh_error_pt: f64, color_error: u8) -> Result<Self, &'static str> {
        if !mesh_error_pt.is_finite() || mesh_error_pt < 0. {
            return Err("SVG mesh error must be finite and nonnegative");
        }
        Ok(Self { mesh_error_pt, color_error })
    }

    fn step(self) -> i64 {
        // The furthest point in a square quantizer is half its diagonal.
        let width = self.mesh_error_pt * std::f64::consts::SQRT_2 * MESH_GRID as f64;
        let mut step = 1;
        while step < MESH_GRID && (step * 10) as f64 <= width {
            step *= 10;
        }
        step
    }
}

pub(super) struct Precision {
    pub step: i64,
    color_error: u8,
    pinned: Vec<[i64; 2]>,
}

impl Precision {
    pub fn new(spec: SvgSpec, vp: &mut SvgViewport, layer: &PanelLayer) -> Result<Self, RenderError> {
        let mut grid = Self { step: spec.step(), color_error: spec.color_error, pinned: Vec::new() };
        if grid.step == 1 {
            return Ok(grid);
        }
        let faces = || {
            PaintIter::new(&layer.surround).chain(PaintIter::new(&layer.paint)).flat_map(|p| match &p.ink {
                Ink::Surface(s) => s.triangles(),
                Ink::Triangles(ts) => ts.as_slice(),
                _ => &[],
            })
        };
        let work = VisibilityWorkspace::new(vp.budget, faces().count());
        for face in faces() {
            let p = face.p.map(|q| vp.mesh(q));
            if !grid.stable(p) {
                for q in p {
                    work.push("shared SVG mesh vertices", &mut grid.pinned, q.to_array())?;
                }
            }
        }
        grid.pinned.sort_unstable();
        grid.pinned.dedup();
        vp.budget = work.remaining();
        Ok(grid)
    }

    fn snap(&self, p: Point) -> Point {
        let q = self.step;
        Point::from_array(p.to_array().map(|n| ((n as f64 / q as f64).round() as i64) * q))
    }

    // A neighbour may pin any subset of our vertices. Test the extrema
    // of the signed area under all such choices. This is linear in faces,
    // with no iterative repair or alternate mesh for collapsed triangles.
    fn stable(&self, p: [Point; 3]) -> bool {
        let sign = area(p[0], p[1], p[2]).signum();
        let q = p.map(|v| self.snap(v));
        (1..8).all(|mask| {
            let [a, b, c] = std::array::from_fn(|i| if mask & (1 << i) != 0 { q[i] } else { p[i] });
            area(a, b, c).signum() == sign
        })
    }

    pub fn position(&self, p: Point) -> Point {
        if self.step == 1 || self.pinned.binary_search(&p.to_array()).is_ok() {
            p
        } else {
            self.snap(p)
        }
    }

    pub fn rgb(&self, c: Rgb) -> Rgb {
        let e = u16::from(self.color_error);
        let stride = 2 * e + 1;
        c.map(|n| (((u16::from(n) + e) / stride) * stride).min(255) as u8)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use glam::DVec2;
    use mathdraw_core::{ColorRgba, Overlay2DLayer, OverlayNode, ProjectedTri2D, RenderedScene2D};

    #[test]
    fn two_paint_positions_pin_the_same_thin_shared_edge() {
        let mut scene = RenderedScene2D::empty((50., 50.));
        let a = DVec2::new(2.01, 3.03);
        let b = DVec2::new(2.02, 3.04);
        let c = DVec2::new(16.23, 3.02);
        let face = |p| OverlayNode::TriBatch(vec![ProjectedTri2D::from_display(p, [ColorRgba::rgb(1., 0., 0.); 3])]);
        scene.push_overlay(Overlay2DLayer::from_nodes(vec![face([a, b, c]), face([a, c, DVec2::new(16.2, 38.4)])]));
        let mut vp = SvgViewport { ox: 0., oy: 0., page_h: 50., budget: 1 << 20 };
        let grid = Precision::new(SvgSpec::new(0.075, 2).unwrap(), &mut vp, &scene.layers[0]).unwrap();
        assert_eq!(grid.snap(vp.mesh(a)), grid.snap(vp.mesh(b)));
        for p in [a, b, c] {
            assert_eq!(grid.position(vp.mesh(p)), vp.mesh(p));
        }
        assert_eq!(grid.position(Point::new(923, 804)), Point::new(920, 800));
    }

    #[test]
    fn every_colour_and_displacement_obeys_its_budget() {
        for e in [0, 1, 2, 3, 7, 100, 255] {
            for err in [0., 0.01, 0.07, 0.075, 1.] {
                let spec = SvgSpec::new(err, e).unwrap();
                let grid = Precision { step: spec.step(), color_error: e, pinned: vec![] };
                for v in 0..=255u8 {
                    assert!(v.abs_diff(grid.rgb([v; 3])[0]) <= e);
                    let p = Point::new(i64::from(v), -i64::from(v));
                    assert!((grid.position(p) - p).as_dvec2().length() <= err * MESH_GRID as f64);
                }
            }
        }
        for v in [-1., f64::NAN, f64::INFINITY] {
            assert!(SvgSpec::new(v, 0).is_err());
        }
    }
}
