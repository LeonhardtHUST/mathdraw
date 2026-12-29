use glam::DVec2 as V;

pub(crate) fn dist_sq_point_segment(p: V, a: V, b: V) -> f64 {
    let ab = b - a;
    let len_sq = ab.length_squared();
    if len_sq == 0.0 {
        return p.distance_squared(a);
    }
    let t = ((p - a).dot(ab) / len_sq).clamp(0.0, 1.0);
    p.distance_squared(a + ab * t)
}

fn max_line_error(pts: &[V], p0: V, p1: V) -> (f64, usize) {
    let delta = p1 - p0;
    let denom = delta.length_squared().max(f64::EPSILON);
    let mut best = 0.0;
    let mut split = pts.len() / 2;
    for (i, &p) in pts.iter().enumerate().skip(1).take(pts.len() - 2) {
        let v = p - p0;
        let d = (v - delta * (v.dot(delta) / denom).clamp(0.0, 1.0)).length_squared();
        if d > best {
            best = d;
            split = i;
        }
    }
    (best, split)
}

/// Douglas-Peucker indices. Bound the error of each complete chord,
/// including all the original samples between its endpoints.
pub fn dp_simplify_idx(pts: &[V], err_sq: f64) -> Vec<usize> {
    simplify_with_knots(pts, err_sq, |i| pts[i])
}

/// Fit to the actual output chord. The caller pins or quantizes each
/// retained endpoint inside the error ball of the corresponding sample.
pub fn simplify_with_knots(pts: &[V], err_sq: f64, knot: impl Fn(usize) -> V) -> Vec<usize> {
    if pts.len() < 3 {
        return (0..pts.len()).collect();
    }
    let mut out = vec![0usize];
    let mut stack = vec![(0usize, pts.len() - 1)];
    while let Some((a, b)) = stack.pop() {
        let (err, split) = max_line_error(&pts[a..=b], knot(a), knot(b));
        if err > err_sq {
            stack.extend([(a + split, b), (a, a + split)]);
        } else {
            out.push(b);
        }
    }
    out
}

/// Simplify a closed ring with no privileged closing edge. Start the
/// two chains at a distant vertex so a collinear knot at the seam can go.
pub fn simplify_ring(mut ring: Vec<V>, error: f64) -> Vec<V> {
    let Some(&p) = ring.first() else { return ring };
    let (start, _) = ring
        .iter()
        .enumerate()
        .max_by(|(_, a), (_, b)| a.distance_squared(p).total_cmp(&b.distance_squared(p)))
        .unwrap();
    ring.rotate_left(start);
    ring.push(ring[0]);
    let mut indices = dp_simplify_idx(&ring, error.powi(2));
    indices.pop();
    indices.into_iter().map(|i| ring[i]).collect()
}
