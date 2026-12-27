use glam::DVec2 as V;

fn max_line_error(pts: &[V]) -> (f64, usize) {
    let p0 = pts[0];
    let delta = pts[pts.len() - 1] - p0;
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
pub(crate) fn dp_simplify_idx(pts: &[V], err_sq: f64) -> Vec<usize> {
    if pts.len() < 3 {
        return (0..pts.len()).collect();
    }
    let mut out = vec![0usize];
    let mut stack = vec![(0usize, pts.len() - 1)];
    while let Some((a, b)) = stack.pop() {
        let (err, split) = max_line_error(&pts[a..=b]);
        if err > err_sq {
            stack.extend([(a + split, b), (a, a + split)]);
        } else {
            out.push(b);
        }
    }
    out
}
