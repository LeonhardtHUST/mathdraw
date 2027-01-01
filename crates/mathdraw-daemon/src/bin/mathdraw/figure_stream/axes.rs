//! Bounded axis layout in physical points. Only tick labels use decimal normalization;
//! samples always go through their own original binary64 coordinate ranges.
use super::drawing::{label, line, number, path, start, INK};
use super::spec::{Figure, Kind};
use super::{err, Result};
use mathdraw_core::{ColorRgba, OverlayNode, StrokeStyle};

pub(super) const LEFT: f64 = 48.;
pub(super) const RIGHT: f64 = 16.;
pub(super) const BOTTOM: f64 = 34.;
const GRID: ColorRgba = ColorRgba::rgb(0.84, 0.87, 0.90);
const MAX_TICKS: usize = 16;

pub(super) fn top(f: &Figure) -> f64 {
    f.size_pt[1]
        - match f.kind {
            Kind::Triangles2dVertexScalar => 60.,
            Kind::Triangles2dScalar => 42.,
            _ => 23.,
        }
}

pub(super) fn plot(f: &Figure) -> Result<[f64; 4]> {
    let [mut l, mut r, mut b, mut t] = [LEFT, f.size_pt[0] - RIGHT, BOTTOM, top(f)];
    if f.kind != Kind::Triangles2dVertexScalar || f.x_unit != f.y_unit {
        return Ok([l, r, b, t]);
    }
    let (w, h) = (r - l, t - b);
    let dx = f.x_range[1] - f.x_range[0];
    let dy = f.y_range[1] - f.y_range[0];
    // Choose the shorter fitted dimension before multiplying, avoiding overflow.
    let ratio = dx / dy;
    if ratio >= w / h {
        let gap = (h - w / ratio) / 2.0;
        b += gap;
        t -= gap;
    } else {
        let gap = (w - h * ratio) / 2.0;
        l += gap;
        r -= gap;
    }
    if r - l < 64.0 || t - b < 34.0 {
        return err("SIZE", "equal-aspect plot too narrow for labelled axes; pad display range or enlarge page");
    }
    Ok([l, r, b, t])
}

#[derive(Debug)]
struct Axis {
    ticks: Vec<(f64, String)>,
    caption: String,
}

fn power(span: f64) -> f64 {
    let e = span.log10().floor();
    if (-2.0..=3.0).contains(&e) {
        return 1.0;
    }
    // 10^-324 is not representable; that last bin uses its actual span as the unit.
    let p = 10f64.powf(e);
    if p > 0.0 && p.is_finite() {
        p
    } else {
        span
    }
}

fn major_step(span: f64, n: usize) -> f64 {
    let raw = span / (n as f64);
    let decade = 10f64.powf(raw.log10().floor());
    let m = raw / decade;
    let coefficient = if m < 1.5 {
        1.0
    } else if m < 3.5 {
        2.0
    } else if m < 7.5 {
        5.0
    } else {
        10.0
    };
    coefficient * decade
}

impl Axis {
    fn new(name: &str, unit: &str, [a, b]: [f64; 2], count: usize) -> Self {
        let span = b - a;
        let offset = if a.abs().max(b.abs()) / span > 1000.0 { a } else { 0.0 };
        let scale = power(span);
        let lo = (a - offset) / scale;
        let hi = (b - offset) / scale;
        let width = hi - lo;
        let n = count.clamp(2, 8);
        let coarse = major_step(width, n);
        let step = if (hi / coarse).floor() - (lo / coarse).ceil() < 1.0 { major_step(width, 2 * n) } else { coarse };
        let start = (lo / step).ceil();
        let precision = (-step.log10().floor()).clamp(0.0, 8.0) as usize;
        let ticks = (0..MAX_TICKS)
            .map(|n| (start + n as f64) * step)
            .filter(|v| *v >= lo && *v <= hi)
            .map(|v| ((v - lo) / width, format!("{:.*}", precision, if v == 0.0 { 0.0 } else { v })))
            .collect();
        let caption = match (offset == 0.0, scale == 1.0) {
            (true, true) => format!("{name} [{unit}]"),
            (true, false) => format!("{name} [{unit}] = tick × {}", number(scale)),
            (false, true) => format!("{name} [{unit}] = {} + tick", number(offset)),
            (false, false) => format!("{name} [{unit}] = {} + tick × {}", number(offset), number(scale)),
        };
        Self { ticks, caption }
    }
}

pub(super) struct Axes {
    back: Vec<OverlayNode>,
    front: Vec<OverlayNode>,
}
impl Axes {
    pub(super) fn take(self) -> (Vec<OverlayNode>, Vec<OverlayNode>) {
        (self.back, self.front)
    }
    pub(super) fn new(f: &Figure) -> Result<Self> {
        let [l, r, b, t] = plot(f)?;
        let x = Axis::new("x", &f.x_unit, f.x_range, ((r - l) / 61.0) as usize);
        let y = Axis::new("y", &f.y_unit, f.y_range, ((t - b) / 28.0) as usize);
        let mut grid = vec![];
        let mut ticks = vec![start([l, b]), line([r, b]), line([r, t]), line([l, t]), mathdraw_core::PathCmd::Close];
        let mut labels = vec![];
        for (u, s) in &x.ticks {
            let at = l + (r - l) * u;
            grid.extend([start([at, b]), line([at, t])]);
            ticks.extend([start([at, b]), line([at, b - 3.])]);
            labels.push(label(s, at, b - 6., 2.0 * RIGHT - 2., [0.5, 1.0])?);
        }
        for (u, s) in &y.ticks {
            let at = b + (t - b) * u;
            grid.extend([start([l, at]), line([r, at])]);
            ticks.extend([start([l, at]), line([l - 3., at])]);
            labels.push(label(s, l - 6., at, l - 9., [1.0, 0.5])?);
        }
        labels.push(label(&x.caption, (l + r) / 2.0, 5., r - l + 12., [0.5, 0.0])?);
        labels.push(label(&y.caption, l, t + 7., r - l + 8., [0.0, 0.0])?);
        let mut front = vec![path(ticks, None, Some(StrokeStyle::solid(INK, 0.6)))];
        front.extend(labels);
        Ok(Self { back: vec![path(grid, None, Some(StrokeStyle::solid(GRID, 0.35)))], front })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn finite_bounded_distinguishable_ticks_at_extreme_scales() {
        for range in [
            [0., 1.],
            [-9., 7.],
            [2.0, 32.0],
            [1e18, 1e18 + 128.],
            [0., f64::from_bits(2)],
            [-f64::MAX, 0.],
            [-2e-300, 8e-300],
            [12345.63, 12345.67],
        ] {
            for n in 2..=8 {
                let a = Axis::new("time", "s", range, n);
                assert!((2..=MAX_TICKS).contains(&a.ticks.len()), "{range:?} {n} {a:?}");
                assert!(a.ticks.iter().all(|(u, _)| (0.0..=1.0).contains(u)));
                assert!(a.ticks.windows(2).all(|w| w[0].0 < w[1].0 && w[0].1 != w[1].1));
            }
        }
    }
}
