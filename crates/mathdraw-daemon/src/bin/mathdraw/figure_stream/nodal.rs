//! Piecewise-linear scalar bands on provided planar triangles.
//! Compute each crossing on the original edge, ordered by scalar, never
//! on an already clipped polygon. Opposite mesh edge orientations therefore
//! use exactly the same floating-point evaluation for a shared crossing.
use super::drawing::{caption, cell_color, label, line, path, point, start};
use super::spec::{unit_position, Figure, MAX_NODAL_POLYGONS, NODAL_BANDS};
use super::{err, Result};
use mathdraw_core::{ColorRgba, OverlayNode, PathCmd};
use std::collections::HashMap;

#[derive(Clone, Copy, Debug)]
struct Vertex {
    p: [f64; 2],
    t: f64,
}

fn det(a: [f64; 2], b: [f64; 2], c: [f64; 2]) -> f64 {
    (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
}

fn canonical(mut v: [Vertex; 3]) -> Result<[Vertex; 3]> {
    // First vertex is canonical and orientation is counterclockwise.
    let first = (0..3).min_by(|&a, &b| v[a].p[0].total_cmp(&v[b].p[0]).then(v[a].p[1].total_cmp(&v[b].p[1]))).unwrap();
    v.rotate_left(first);
    let area = det(v[0].p, v[1].p, v[2].p);
    if area == 0.0 {
        return err("DEGENERATE", "nodal triangle has zero projected area");
    }
    if area < 0.0 {
        v.swap(1, 2);
    }
    Ok(v)
}

fn crossing(mut a: Vertex, mut b: Vertex, t: f64) -> Option<[f64; 2]> {
    if a.t > b.t {
        std::mem::swap(&mut a, &mut b);
    }
    if !(a.t < t && t < b.t) {
        return None;
    }
    let u = (t - a.t) / (b.t - a.t);
    Some([a.p[0] + u * (b.p[0] - a.p[0]), a.p[1] + u * (b.p[1] - a.p[1])])
}

fn band(t: f64) -> usize {
    ((t * NODAL_BANDS as f64) as usize).min(NODAL_BANDS - 1)
}
fn boundary(i: usize) -> f64 {
    i as f64 / NODAL_BANDS as f64
}
fn paint(i: usize) -> ColorRgba {
    cell_color((i as f64 + 0.5) / NODAL_BANDS as f64)
}

fn polygon(v: [Vertex; 3], i: usize) -> Vec<[f64; 2]> {
    let (lo, hi) = (boundary(i), boundary(i + 1));
    let mut out = Vec::with_capacity(5);
    for j in 0..3 {
        let (a, b) = (v[j], v[(j + 1) % 3]);
        if (lo..=hi).contains(&a.t) {
            out.push(a.p);
        }
        // Append crossings in travel order, but evaluate them in scalar order.
        let thresholds = if a.t <= b.t { [lo, hi] } else { [hi, lo] };
        out.extend(thresholds.into_iter().filter_map(|t| crossing(a, b, t)));
    }
    out.dedup();
    if out.len() > 1 && out.first() == out.last() {
        out.pop();
    }
    out
}

fn filled(poly: Vec<[f64; 2]>, i: usize) -> Option<OverlayNode> {
    if poly.len() < 3 {
        return None;
    }
    let area = poly[1..].windows(2).map(|w| det(poly[0], w[0], w[1])).sum::<f64>();
    // Closed clipping includes measure-zero boundaries in both adjacent bands.
    if area == 0.0 {
        return None;
    }
    let mut commands = vec![start(poly[0])];
    commands.extend(poly[1..].iter().copied().map(line));
    commands.push(PathCmd::Close);
    Some(path(commands, Some(paint(i)), None))
}

fn bits(v: f64) -> u64 {
    if v == 0.0 {
        0
    } else {
        v.to_bits()
    }
}

#[derive(Default)]
pub(super) struct NodalDrawing {
    values: HashMap<[u64; 2], u64>,
    polygons: Vec<OverlayNode>,
}
impl NodalDrawing {
    fn vertex(&mut self, d: [f64; 3], f: &Figure) -> Result<Vertex> {
        let [x, y, value] = d;
        let p = point(x, y, f)?;
        let t = unit_position(value, f.value_range.expect("validated figure"))?;
        let previous = self.values.insert([bits(x), bits(y)], bits(value));
        if previous.is_some_and(|v| v != bits(value)) {
            return err("NODE_CONFLICT", "coincident input nodes carry different scalars");
        }
        Ok(Vertex { p, t })
    }
    pub(super) fn add(&mut self, row: &[u8], f: &Figure) -> Result<()> {
        let mut v = [Vertex { p: [0.0; 2], t: 0.0 }; 3];
        let (vertices, remainder) = row.as_chunks::<24>();
        debug_assert!(remainder.is_empty(), "validated row");
        for (vertex, chunk) in v.iter_mut().zip(vertices) {
            let (columns, remainder) = chunk.as_chunks::<8>();
            debug_assert!(remainder.is_empty());
            let d = std::array::from_fn(|i| f64::from_le_bytes(columns[i]));
            *vertex = self.vertex(d, f)?;
        }
        let [first, last] = [v.iter().map(|x| band(x.t)).min().unwrap(), v.iter().map(|x| band(x.t)).max().unwrap()];
        let v = canonical(v)?;
        for i in first..=last {
            if let Some(poly) = filled(polygon(v, i), i) {
                if self.polygons.len() >= MAX_NODAL_POLYGONS {
                    return err("BUDGET", "nodal band polygon ceiling exceeded");
                }
                self.polygons.push(poly);
            }
        }
        Ok(())
    }

    pub(super) fn nodes(self) -> Vec<OverlayNode> {
        self.polygons
    }
}

pub(super) fn legend(nodes: &mut Vec<OverlayNode>, f: &Figure) -> Result<()> {
    let (range, unit) = (f.value_range.expect("validated figure"), f.value_unit.as_deref().expect("validated figure"));
    let [w, h] = f.size_pt;
    let left = super::axes::LEFT;
    let width = w - left - super::axes::RIGHT;
    let y = h - 15.;
    for i in 0..NODAL_BANDS {
        let a = left + width * boundary(i);
        let b = left + width * boundary(i + 1);
        nodes.push(path(
            vec![start([a, y]), line([b, y]), line([b, y + 7.]), line([a, y + 7.]), PathCmd::Close],
            Some(paint(i)),
            None,
        ));
    }
    nodes.push(label(&caption("color scale", range, unit), left, h - 26., width, [0., 0.])?);
    nodes.push(label(
        "Linear field: 16 equal bands; lower included, last includes high",
        left,
        h - 39.,
        width,
        [0., 0.],
    )?);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn v(x: f64, y: f64, t: f64) -> Vertex {
        Vertex { p: [x, y], t }
    }
    fn area(poly: &[[f64; 2]]) -> f64 {
        if poly.len() < 3 {
            return 0.0;
        }
        poly[1..].windows(2).map(|p| det(poly[0], p[0], p[1])).sum::<f64>() / 2.0
    }
    #[test]
    fn analytic_x_bands_partition_a_triangle_and_reverse_exactly() {
        let vertices = [v(0., 0., 0.), v(1., 0., 1.), v(0., 1., 0.)];
        let forward = canonical(vertices).unwrap();
        let reverse = canonical([vertices[1], vertices[0], vertices[2]]).unwrap();
        for i in 0..NODAL_BANDS {
            let poly = polygon(forward, i);
            assert_eq!(poly, polygon(reverse, i));
            let (a, b) = (boundary(i), boundary(i + 1));
            assert_eq!(area(&poly), (b - a) - (b * b - a * a) / 2.);
            assert!(poly.iter().all(|&[x, y]| (a..=b).contains(&x) && x + y <= 1.0));
        }
    }
    #[test]
    fn opposite_traversal_shared_crossings_are_bit_identical() {
        let a = v(48.1567, 22.4381, 0.0133);
        let b = v(523.0097, 319.7724, 0.89231);
        for i in 1..NODAL_BANDS {
            let one = crossing(a, b, boundary(i));
            let two = crossing(b, a, boundary(i));
            assert_eq!(one.map(|p| p.map(f64::to_bits)), two.map(|p| p.map(f64::to_bits)));
        }
    }
    #[test]
    fn arbitrary_nodal_affine_fields_partition_area_and_constant_has_one_band() {
        for (t0, t1, t2) in [(0.02, 0.51, 0.98), (0.74, 0.17, 0.23), (0., 1., 0.5), (0.5, 0.5, 0.5), (1., 1., 1.)] {
            let vertices = canonical([v(0., 0., t0), v(2., 0., t1), v(0., 3., t2)]).unwrap();
            let lo = band(t0.min(t1).min(t2));
            let hi = band(t0.max(t1).max(t2));
            let mut total = 0.;
            for i in lo..=hi {
                let poly = polygon(vertices, i);
                total += area(&poly);
                for &p in &poly {
                    let scalar = t0 + (t1 - t0) * p[0] / 2. + (t2 - t0) * p[1] / 3.;
                    // Machine rounding only; fixture in unitless normalized coordinates.
                    assert!(scalar >= boundary(i) - 8. * f64::EPSILON && scalar <= boundary(i + 1) + 8. * f64::EPSILON);
                }
            }
            assert!((total - 3.).abs() < 32. * f64::EPSILON);
            if t0 == t1 && t1 == t2 {
                assert_eq!(lo, hi);
            }
        }
    }
}
