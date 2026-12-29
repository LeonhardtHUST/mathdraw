//! Perceptual quantization + Lagrangian RDO (J = D + lambda * R) 2D curve fitter.
//! Models the 2nd-order predictive ZigZag-LEB128 bit cost of MDVA `CAP_PATH_PREDICTIVE`
//! so each smooth span picks the rate-distortion optimal representation (cubic Bezier vs DP polyline).

use glam::DVec2 as V;
use mathdraw_core::tolerance::transform as tol;
use mathdraw_core::PathCmd;
use serde::{Deserialize, Serialize};

use mathdraw_core::geometry::polyline::simplify_with_knots;

/// Perceptual layer profile (analogous to H.264 QP + RDO Lagrange multiplier).
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct RdoProfile {
    /// Maximum allowed geometric deviation in points.
    pub max_err_pt: f64,
    /// Perceptual coordinate quantization step in points (0 disables quantization).
    pub qp_pt: f64,
    /// Lagrange multiplier weighting estimated encoded bits against squared pt error.
    pub lambda: f64,
}

fn quant(v: V, qp: f64) -> V {
    if qp <= 0.0 {
        return v;
    }
    V::new((v.x / qp).round() * qp, (v.y / qp).round() * qp)
}

impl RdoProfile {
    pub fn validate(self) -> super::Result<()> {
        if [self.max_err_pt, self.qp_pt, self.lambda].iter().all(|x| x.is_finite() && *x >= 0.) {
            return Ok(());
        }
        Err(super::Error::invalid("RDO error, quantum and weight must be finite and nonnegative"))
    }
}

fn ln(p: V) -> PathCmd {
    PathCmd::LineTo { x: p.x, y: p.y }
}
fn cubic(a: V, b: V, c: V) -> PathCmd {
    PathCmd::CubicTo { x1: a.x, y1: a.y, x2: b.x, y2: b.y, x: c.x, y: c.y }
}

fn eval_cubic(p0: V, c1: V, c2: V, p3: V, t: f64) -> V {
    let s = 1.0 - t;
    p0 * (s * s * s) + c1 * (3.0 * s * s * t) + c2 * (3.0 * s * t * t) + p3 * (t * t * t)
}

fn eval_cubic_d1(p0: V, c1: V, c2: V, p3: V, t: f64) -> V {
    let s = 1.0 - t;
    (c1 - p0) * (3.0 * s * s) + (c2 - c1) * (6.0 * s * t) + (p3 - c2) * (3.0 * t * t)
}

fn eval_cubic_d2(p0: V, c1: V, c2: V, p3: V, t: f64) -> V {
    let s = 1.0 - t;
    (c2 - c1 * 2.0 + p0) * (6.0 * s) + (p3 - c2 * 2.0 + c1) * (6.0 * t)
}

fn residual_bits(r: i64) -> f64 {
    let zz = ((r << 1) ^ (r >> 63)) as u64;
    1.5 + (64 - (zz + 1).leading_zeros()) as f64
}

fn to_q(v: V) -> (i64, i64) {
    let q = |x: f64| i64::from((x * tol::RDO_COORDINATES_PER_PT).round() as i32);
    (q(v.x), q(v.y))
}

fn estimate_line_bits(dp: &[V]) -> f64 {
    let mut bits = 0.0;
    let (mut cx, mut cy) = to_q(dp[0]);
    let (mut pdx, mut pdy) = (0i64, 0i64);
    for &p in &dp[1..] {
        let (qx, qy) = to_q(p);
        let (dx, dy) = (qx - cx, qy - cy);
        bits += 2.0 + residual_bits(dx - pdx) + residual_bits(dy - pdy);
        pdx = dx;
        pdy = dy;
        cx = qx;
        cy = qy;
    }
    bits
}

fn estimate_cubic_bits(p0: V, c1: V, c2: V, p3: V) -> f64 {
    let (q0x, q0y) = to_q(p0);
    let (q1x, q1y) = to_q(c1);
    let (q2x, q2y) = to_q(c2);
    let (q3x, q3y) = to_q(p3);
    let (c1x, c1y) = (q1x - q0x, q1y - q0y);
    let (c2x, c2y) = (q2x - q1x, q2y - q1y);
    let (c3x, c3y) = (q3x - q2x, q3y - q2y);
    2.0 + residual_bits(c1x)
        + residual_bits(c1y)
        + residual_bits(c2x - c1x)
        + residual_bits(c2y - c1y)
        + residual_bits(c3x - c2x)
        + residual_bits(c3y - c2y)
}

// The source lies in the convex capsule of each output chord. Continuous
// projection covers that chord in the reverse direction too, up to the two
// endpoint errors. Use the actual quantized coordinates in both tests.
fn polyline_distortion(pts: &[V], idxs: &[usize], q: &[V], limit: f64) -> Option<f64> {
    let mut sum = 0.;
    let mut worst = 0f64;
    for (ij, pair) in idxs.windows(2).zip(q.windows(2)) {
        let (a, b) = (pair[0], pair[1]);
        if pts[ij[0]].distance_squared(a) > limit || pts[ij[1]].distance_squared(b) > limit {
            return None;
        }
        let delta = b - a;
        let denom = delta.length_squared().max(f64::MIN_POSITIVE);
        for &p in &pts[ij[0]..=ij[1]] {
            let t = ((p - a).dot(delta) / denom).clamp(0., 1.);
            let dist = p.distance_squared(a + t * delta);
            if !dist.is_finite() || dist > limit {
                return None;
            }
            worst = worst.max(dist);
            sum += dist;
        }
    }
    Some(sum / pts.len() as f64 + 0.5 * worst)
}

fn chord_params(pts: &[V]) -> Vec<f64> {
    let mut u = Vec::with_capacity(pts.len());
    u.push(0.0);
    let mut total = 0.0;
    for w in pts.windows(2) {
        total += (w[1] - w[0]).length();
        u.push(total);
    }
    let inv = if total > f64::EPSILON { 1.0 / total } else { 0.0 };
    for x in &mut u {
        *x *= inv;
    }
    *u.last_mut().unwrap() = 1.;
    u
}

// The knot positions are fixed by the parent span. Solve both vector
// controls in least squares with those *output* endpoints, not their
// pre-quantization coordinates.
fn solve_cubic(pts: &[V], u: &[f64], p0: V, p3: V) -> (V, V) {
    let (mut a, mut b, mut c, mut x, mut y) = (0., 0., 0., V::ZERO, V::ZERO);
    for (&p, &t) in pts.iter().zip(u) {
        let s = 1. - t;
        let (r, q) = (3. * s * s * t, 3. * s * t * t);
        let v = p - p0 * s.powi(3) - p3 * t.powi(3);
        a += r * r;
        b += r * q;
        c += q * q;
        x += r * v;
        y += q * v;
    }
    let det = a * c - b * b;
    if det.abs() > tol::RDO_FIT_DET_MIN {
        ((c * x - b * y) / det, (a * y - b * x) / det)
    } else {
        (p0.lerp(p3, 1. / 3.), p0.lerp(p3, 2. / 3.))
    }
}

fn reparameterize(pts: &[V], u: &mut [f64], p0: V, c1: V, c2: V, p3: V) {
    for i in 1..pts.len() - 1 {
        let t = u[i];
        let q = eval_cubic(p0, c1, c2, p3, t) - pts[i];
        let q1 = eval_cubic_d1(p0, c1, c2, p3, t);
        let q2 = eval_cubic_d2(p0, c1, c2, p3, t);
        let denom = q1.dot(q1) + q.dot(q2);
        if denom.abs() > tol::RDO_CHORD_LEN_SQ_MIN {
            u[i] = (t - q.dot(q1) / denom).clamp(u[i - 1], u[i + 1]);
        }
    }
}

fn cubic_error_stats(pts: &[V], u: &[f64], p0: V, c1: V, c2: V, p3: V) -> (f64, f64, usize) {
    let mut best = 0.0;
    let mut sum = 0.0;
    let mut split = pts.len() / 2;
    for i in 1..pts.len() - 1 {
        let d = (pts[i] - eval_cubic(p0, c1, c2, p3, u[i])).length_squared();
        sum += d;
        if d > best {
            best = d;
            split = i;
        }
    }
    (best, sum / (pts.len().max(1) as f64) + 0.5 * best, split)
}

fn fit_cubic_rdo(slice: &[V], err_sq: f64, qp: f64, start: V, end: V) -> Result<(V, V, f64), usize> {
    let mut u = chord_params(slice);
    let mut split = slice.len() / 2;
    let mut best = f64::INFINITY;
    for _ in 0..tol::RDO_REFINEMENTS {
        let (a, b) = solve_cubic(slice, &u, start, end);
        let (first, second) = (quant(a, qp), quant(b, qp));
        let (max, loss, worst) = cubic_error_stats(slice, &u, start, first, second, end);
        if max <= err_sq && certified(slice, &u, [start, first, second, end], err_sq) {
            return Ok((first, second, loss));
        }
        if max < best {
            best = max;
            split = worst;
        }
        if max > err_sq * tol::RDO_REPARAMETERIZE_RATIO_SQ {
            break;
        }
        reparameterize(slice, &mut u, start, a, b, end);
    }
    Err(split)
}

// Restrict the cubic to each parameter interval and subtract the
// degree-elevated input segment. The convex hull bounds their distance
// for every parameter, in both directions, including between samples.
fn certified(pts: &[V], u: &[f64], curve: [V; 4], limit: f64) -> bool {
    if u.first() != Some(&0.) || u.last() != Some(&1.) {
        return false;
    }
    let [p0, a, b, p3] = curve;
    let v = |t| eval_cubic(p0, a, b, p3, t);
    let d = |t| eval_cubic_d1(p0, a, b, p3, t);
    pts.windows(2).zip(u.windows(2)).all(|(p, q)| {
        let (s, t) = (q[0], q[1]);
        if t < s {
            return false;
        }
        let h = (t - s) / 3.;
        let (start, end) = (v(s), v(t));
        let control = [start, start + h * d(s), end - h * d(t), end];
        control.iter().enumerate().all(|(k, c)| c.distance_squared(p[0].lerp(p[1], k as f64 / 3.)) <= limit)
    })
}

// A shared boundary knot has one grid image. Pin it if snapping would
// already exhaust the geometric allowance, even in a two-point span.
fn knot(p: V, prof: RdoProfile) -> V {
    let q = quant(p, prof.qp_pt);
    if p.distance(q) <= prof.max_err_pt {
        q
    } else {
        p
    }
}

/// Remove an interior knot only when the longer chord certifies against
/// every original sample it replaces. A stack avoids rescanning the path.
fn prune_chords(pts: &[V], err_sq: f64, q: impl Fn(usize) -> V) -> Vec<usize> {
    let mut result = Vec::new();
    for end in simplify_with_knots(pts, err_sq, &q) {
        while result.len() > 1 {
            let start = result[result.len() - 2];
            if polyline_distortion(pts, &[start, end], &[q(start), q(end)], err_sq).is_none() {
                break;
            }
            result.pop();
        }
        result.push(end);
    }
    result
}

fn fit_smooth_span(out: &mut Vec<PathCmd>, pts: &[V], prof: RdoProfile, boundary: bool) {
    let err_sq = prof.max_err_pt.powi(2);
    let project = |p| if boundary { knot(p, prof) } else { p };
    let mut stack = vec![(0usize, pts.len() - 1)];
    while let Some((a, b)) = stack.pop() {
        let slice = &pts[a..=b];
        let (first, last) = (project(pts[a]), project(pts[b]));
        if slice.len() == 2 {
            if first != last {
                out.push(ln(last));
            }
            continue;
        }
        let q = |i| {
            if i == 0 {
                first
            } else if i == b - a {
                last
            } else {
                knot(slice[i], prof)
            }
        };
        let idx = prune_chords(slice, err_sq, q);
        let lines = idx.iter().copied().map(q).collect::<Vec<_>>();
        let d = polyline_distortion(slice, &idx, &lines, err_sq).unwrap_or(f64::INFINITY);
        let j = d + prof.lambda * estimate_line_bits(&lines);
        if lines.len() > 3 {
            match fit_cubic_rdo(slice, err_sq, prof.qp_pt, first, last) {
                Ok((c1, c2, d)) if d + prof.lambda * estimate_cubic_bits(first, c1, c2, last) <= j => {
                    out.push(cubic(c1, c2, last));
                    continue;
                }
                Err(split) if lines.len() > 5 && split > 0 && split < slice.len() - 1 => {
                    stack.extend([(a + split, b), (a, a + split)]);
                    continue;
                }
                _ => {}
            }
        }
        out.extend(lines.windows(2).filter(|w| w[0] != w[1]).map(|w| ln(w[1])));
    }
}

fn corners(pts: &[V], allowance: f64) -> Vec<usize> {
    // Paint boundaries can contain a staircase of sharp subpixel turns.
    // Detect their corners at the requested scale, but always certify the
    // resulting spans against every original point. Pen corners stay exact.
    let support = if allowance > 0. {
        simplify_with_knots(pts, allowance * allowance, |i| pts[i])
    } else {
        (0..pts.len()).collect()
    };
    let mut corners = vec![0];
    for w in support.windows(3) {
        let a = (pts[w[1]] - pts[w[0]]).normalize_or_zero();
        let b = (pts[w[2]] - pts[w[1]]).normalize_or_zero();
        if a.dot(b) < tol::RDO_CORNER_COS {
            corners.push(w[1]);
        }
    }
    corners.push(pts.len() - 1);
    corners
}

/// Computes oriented polygon area of a closed 2D ring (first == last or open).
pub fn ring_area_2d(pts: &[V]) -> f64 {
    if pts.len() < 3 {
        return 0.0;
    }
    let mut sum = 0.0;
    for w in pts.windows(2) {
        sum += w[0].x * w[1].y - w[1].x * w[0].y;
    }
    let last = pts[pts.len() - 1];
    let first = pts[0];
    if (last - first).length_squared() > f64::EPSILON {
        sum += last.x * first.y - first.x * last.y;
    }
    0.5 * sum
}

/// Detect corners on the input geometry. The fitter tests quantized
/// candidate spans against that same geometry, including shared knots.
pub fn append_boundary(out: &mut Vec<PathCmd>, ring: &[V], profile: RdoProfile) {
    let offset = out.len();
    fit_path(out, ring, true, profile, true);
    let fit = out[offset..].iter().filter_map(super::paths::end_point).collect::<Vec<_>>();
    if ring_area_2d(&fit) * ring_area_2d(ring) <= 0. {
        out.truncate(offset);
        super::paths::poly(out, ring, true);
    }
}

/// Appends a 2D polyline or closed ring fitted with perceptual quantization + Lagrangian RDO.
pub fn append_fitted_2d(path: &mut Vec<PathCmd>, pts: &[V], closed: bool, prof: RdoProfile) {
    fit_path(path, pts, closed, prof, false);
}

fn fit_path(path: &mut Vec<PathCmd>, pts: &[V], closed: bool, prof: RdoProfile, boundary: bool) {
    let mut v = pts.to_vec();
    v.dedup();
    if v.len() < 2 {
        return;
    }
    let q0 = v[0];
    if closed && v.last() != Some(&q0) {
        v.push(q0);
    }
    let q0 = if boundary { knot(q0, prof) } else { q0 };
    path.push(PathCmd::MoveTo { x: q0.x, y: q0.y });
    let corners = corners(&v, if boundary { prof.max_err_pt } else { 0. });
    if prof.max_err_pt == 0. {
        path.extend(v[1..].iter().copied().map(ln));
    } else if closed && corners.len() == 2 && v.len() > 4 {
        let mid = v.len() / 2;
        fit_smooth_span(path, &v[..=mid], prof, boundary);
        fit_smooth_span(path, &v[mid..], prof, boundary);
    } else {
        for w in corners.windows(2) {
            fit_smooth_span(path, &v[w[0]..=w[1]], prof, boundary);
        }
    }
    if closed {
        // Close supplies the final straight edge. A closing cubic carries shape.
        if matches!(path.last(), Some(PathCmd::LineTo { x, y }) if (*x, *y) == (q0.x, q0.y)) {
            path.pop();
        }
        path.push(PathCmd::Close);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_staircase_inside_the_allowed_chord_does_not_force_every_step_to_be_a_corner() {
        let mut ring = vec![V::ZERO];
        for k in 1..=100 {
            let x = f64::from(k);
            ring.extend([V::new(x, x - 1.), V::new(x, x)]);
        }
        ring.push(V::Y * 100.);
        let mut path = vec![];
        append_boundary(&mut path, &ring, RdoProfile { max_err_pt: 0.9, qp_pt: 1., lambda: 0.045 });
        assert!(path.len() <= 6, "{} commands on an admissible chord", path.len());
        assert!(path.contains(&ln(V::splat(100.))));
        assert!(path.contains(&ln(V::Y * 100.)));
    }

    #[test]
    fn a_dense_smooth_boundary_does_not_turn_into_grid_corners() {
        let ring: Vec<_> = (0..720)
            .map(|i| {
                let angle = f64::from(i) * std::f64::consts::TAU / 720.;
                V::new(116.2, 110.3) + V::from_angle(angle) * 100.
            })
            .collect();
        let mut fitted = Vec::new();
        let profile = RdoProfile { max_err_pt: 0.9, qp_pt: 1., lambda: 0.045 };
        append_boundary(&mut fitted, &ring, profile);
        // A regular polygon at this radius needs at most ceil(pi/acos(1-e/r))
        // chords. Allow two subdivisions for each and include Move and Close.
        let chords = (std::f64::consts::PI / (1. - profile.max_err_pt / 100.).acos()).ceil() as usize;
        assert!(fitted.len() <= 2 * chords + 2, "{} commands for a smooth circle", fitted.len());
    }

    #[test]
    fn a_cubic_through_every_sample_still_has_to_obey_the_error_between_samples() {
        let points = [V::ZERO, V::X];
        let curve = [V::ZERO, V::Y, V::X + V::Y, V::X];
        assert!(!certified(&points, &[0., 1.], curve, 0.01));
    }

    #[test]
    fn quantum_cannot_move_endpoints_or_consume_an_unrelated_error_budget() {
        let mut out = vec![];
        let points = [V::new(0.32, 0.), V::new(1., 0.4), V::new(2., 0.3)];
        append_fitted_2d(&mut out, &points, false, RdoProfile { max_err_pt: 0.01, qp_pt: 1., lambda: 1. });
        assert!(matches!(out[0], PathCmd::MoveTo { x: 0.32, y: 0. }));
        assert!(matches!(out[1], PathCmd::LineTo { x: 1., y: 0.4 }));
        assert!(matches!(out[2], PathCmd::LineTo { x: 2., y: 0.3 }));
    }

    #[test]
    fn zero_distortion_preserves_subpixel_corners_and_orientation() {
        let mut out = vec![];
        let points = [V::new(1., 0.), V::new(0.95, 0.04), V::ZERO];
        append_fitted_2d(&mut out, &points, false, RdoProfile { max_err_pt: 0., qp_pt: 0., lambda: 1. });
        assert_eq!(out.len(), 3);
        assert!(matches!(out[1], PathCmd::LineTo { x: 0.95, y: 0.04 }));
    }
}
