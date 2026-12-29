//! Physical pen geometry and the path representation shared by edits and fitting.
use super::{Budget, Error, RdoProfile, Result};
use glam::DVec2 as V;
use kurbo::{CubicBez, ParamCurveArclen};
use mathdraw_core::{tolerance::transform as tol, ColorRgba, FillRule, Ink, Paint, Path2DItem, PathCmd, StrokeStyle};
use PathCmd::*;

pub fn validate_color(c: ColorRgba) -> Result<()> {
    if [c.r, c.g, c.b, c.a].iter().all(|v| (0.0..=1.0).contains(v)) {
        return Ok(());
    }
    Err(Error::invalid("colour components must be finite and in [0,1]"))
}
pub fn validate_pen(p: &StrokeStyle) -> Result<()> {
    validate_color(p.color)?;
    let period = p.dash_pt.iter().sum::<f32>() * if p.dash_pt.len().is_multiple_of(2) { 1. } else { 2. };
    if !p.width_pt.is_finite()
        || p.width_pt < 0.
        || !p.miter_limit.is_finite()
        || p.miter_limit < 1.
        || !p.dash_pt.is_empty() && (!period.is_finite() || period <= 0. || p.dash_pt.iter().any(|d| *d < 0.))
    {
        return Err(Error::invalid("invalid width, dash or miter limit"));
    }
    Ok(())
}

pub fn validate_path(path: &Path2DItem) -> Result<()> {
    if path.fill.is_none() && path.stroke.is_none() {
        return Err(Error::invalid("path has no ink"));
    }
    if let Some(pen) = &path.stroke {
        validate_pen(pen)?;
    }
    if let Some(c) = path.fill {
        validate_color(c)?;
    }
    if !path.dash_offset_pt.is_finite() {
        return Err(Error::invalid("nonfinite dash offset"));
    }
    mathdraw_core::region2::validate_path_cmds(&path.cmds).map_err(Error::invalid)?;
    let mut open = false;
    let mut edges = 0;
    for cmd in &path.cmds {
        match cmd {
            MoveTo { .. } => open = true,
            _ if !open => return Err(Error::invalid("a subpath must begin with MoveTo")),
            Close => open = false,
            _ => edges += 1,
        }
    }
    if edges == 0 {
        return Err(Error::invalid("empty path, use Replace [] to delete ink"));
    }
    Ok(())
}

pub fn charge_path(b: &mut Budget, path: &Path2DItem) -> Result<()> {
    b.array::<PathCmd>("path commands", path.cmds.capacity())?;
    if let Some(pen) = &path.stroke {
        b.array::<f32>("dash pattern", pen.dash_pt.capacity())?;
    }
    Ok(())
}

pub fn charge_paint(b: &mut Budget, item: &Paint) -> Result<()> {
    b.array::<Paint>("output paint", 1)?;
    charge_source(b, &item.source)?;
    match &item.ink {
        Ink::Path(p) => charge_path(b, p)?,
        Ink::Bands(bs) => {
            b.array::<mathdraw_core::Band>("scalar bands", bs.capacity())?;
            for band in bs.iter() {
                charge_path(b, &band.path)?;
            }
        }
        Ink::Group(g) => {
            if let Some(cmds) = &g.clip {
                b.array::<PathCmd>("clip commands", cmds.capacity())?;
            }
            for inner in &g.items {
                charge_paint(b, inner)?;
            }
        }
        _ => {}
    }
    Ok(())
}
pub fn charge_source(b: &mut Budget, s: &mathdraw_core::Source) -> Result<()> {
    b.array::<usize>("child indices", s.child.capacity())?;
    b.array::<usize>("derived indices", s.derived.capacity())
}

pub fn poly(out: &mut Vec<PathCmd>, points: &[V], closed: bool) {
    let Some((p, rest)) = points.split_first() else { return };
    out.push(MoveTo { x: p.x, y: p.y });
    out.extend(rest.iter().map(|q| LineTo { x: q.x, y: q.y }));
    if closed {
        out.push(Close);
    }
}

pub fn stroke(cmds: Vec<PathCmd>, pen: &StrokeStyle, phase: f64) -> Path2DItem {
    Path2DItem {
        cmds,
        stroke: Some(pen.clone()),
        fill: None,
        fill_rule: FillRule::NonZero,
        dash_offset_pt: phase as f32,
    }
}

pub fn region_path(components: &[mathdraw_core::ProfileRegion]) -> Vec<PathCmd> {
    let mut out = vec![];
    for part in components {
        for ring in std::iter::once(&part.outer).chain(&part.holes) {
            let Some((&[x, y], rest)) = ring.split_first() else { continue };
            out.push(MoveTo { x, y });
            out.extend(rest.iter().map(|&[x, y]| LineTo { x, y }));
            out.push(Close);
        }
    }
    out
}

pub fn end_point(cmd: &PathCmd) -> Option<V> {
    match *cmd {
        MoveTo { x, y } | LineTo { x, y } | CubicTo { x, y, .. } | QuadTo { x, y, .. } | ArcTo { x, y, .. } => {
            Some(V::new(x, y))
        }
        Close => None,
    }
}

pub fn length(cmds: &[PathCmd]) -> f64 {
    let mut origin = V::ZERO;
    let mut last = V::ZERO;
    let mut total = 0.;
    for cmd in mathdraw_core::flatten_cmd_to_pdf_ops(cmds) {
        let next = end_point(&cmd).unwrap_or(origin);
        match cmd {
            MoveTo { .. } => origin = next,
            CubicTo { x1, y1, x2, y2, .. } => {
                let curve = CubicBez::new((last.x, last.y), (x1, y1), (x2, y2), (next.x, next.y));
                total += curve.arclen(tol::RDO_ARC_LENGTH_PT);
            }
            _ => total += last.distance(next),
        }
        last = next;
    }
    total
}

fn flatten_cubic(points: &mut Vec<V>, curve: [V; 4], err: f64, budget: &mut Budget) -> Result<()> {
    let mut stack = vec![curve];
    while let Some([a, b, c, d]) = stack.pop() {
        let diff = b.distance(a.lerp(d, 1. / 3.)).max(c.distance(a.lerp(d, 2. / 3.)));
        if diff <= err {
            budget.push("Bezier samples", points, d)?;
            continue;
        }
        let (ab, bc, cd) = (a.midpoint(b), b.midpoint(c), c.midpoint(d));
        let (x, y) = (ab.midpoint(bc), bc.midpoint(cd));
        let mid = x.midpoint(y);
        if !diff.is_finite() || (a == mid && mid == d) {
            return Err(Error::invalid("unresolvable path precision"));
        }
        budget.push("Bezier intervals", &mut stack, [mid, y, cd, d])?;
        budget.push("Bezier intervals", &mut stack, [a, ab, x, mid])?;
    }
    Ok(())
}

fn samples(input: &[PathCmd], allowance: f64, b: &mut Budget) -> Result<Vec<V>> {
    let mut points = b.vector("input knots", input.len())?;
    let mut start = V::ZERO;
    for cmd in mathdraw_core::flatten_cmd_to_pdf_ops(input) {
        if let MoveTo { x, y } = cmd {
            start = V::new(x, y);
        }
        match cmd {
            MoveTo { x, y } | LineTo { x, y } => b.push("linear samples", &mut points, V::new(x, y))?,
            CubicTo { x1, y1, x2, y2, x, y } => {
                let a = *points.last().ok_or_else(|| Error::invalid("missing initial point"))?;
                flatten_cubic(&mut points, [a, V::new(x1, y1), V::new(x2, y2), V::new(x, y)], allowance, b)?;
            }
            Close => b.push("closing knot", &mut points, start)?,
            _ => unreachable!("PDF geometry has no quadratic or elliptical commands"),
        }
    }
    Ok(points)
}

// The two polylines are affine between consecutive knots in their common
// normalized arc domain. The maximum distance occurs at a knot of either.
// Include both flattening errors to bound the motion of the curves as well.
pub fn motion(a: &[PathCmd], b: &[PathCmd], width: f64, budget: &mut Budget) -> Result<f64> {
    if a == b {
        return Ok(0.);
    }
    let mark = budget.mark();
    let tol = (width * tol::RDO_FLATTEN_FRACTION).max(mathdraw_core::ScreenTolerancePt::CONTOUR_SNAP_PT);
    let x = samples(a, tol, budget)?;
    let y = samples(b, tol, budget)?;
    let distance = |ps: &[V]| ps.windows(2).map(|w| w[0].distance(w[1])).sum::<f64>();
    let (sx, sy) = (distance(&x), distance(&y));
    if !(sx + sy).is_finite() {
        return Err(Error::invalid("unbounded path motion"));
    }
    let d = at_knots(&x, &y, sx, sy).max(at_knots(&y, &x, sy, sx));
    budget.release_to(mark);
    Ok(d + 2. * tol)
}

fn at_knots(a: &[V], b: &[V], sa: f64, sb: f64) -> f64 {
    let mut end = 0.;
    let mut j = 0;
    let mut result = a[0].distance(b[0]);
    let mut arc = 0.;
    for pair in a.windows(2) {
        arc += pair[0].distance(pair[1]);
        let target = if sa > 0. { arc / sa * sb } else { 0. };
        while end < target && j + 1 < b.len() {
            end += b[j + 1].distance(b[j]);
            j += 1;
        }
        let to = b[j];
        let from = b[j.saturating_sub(1)];
        let len = to.distance(from);
        let t = if len > 0. { ((end - target) / len).clamp(0., 1.) } else { 0. };
        result = result.max(pair[1].distance(to.lerp(from, t)));
    }
    result
}

fn fit_subpath(input: &[PathCmd], profile: RdoProfile, b: &mut Budget) -> Result<Vec<PathCmd>> {
    let curved = input.iter().any(|c| matches!(c, CubicTo { .. } | QuadTo { .. }));
    let allowance = if curved { profile.max_err_pt * tol::RDO_FLATTEN_FRACTION } else { 0. };
    let closed = matches!(input.last(), Some(Close));
    let points = samples(input, allowance, b)?;
    b.array::<(V, V, f64, usize, PathCmd)>("fit candidates", points.len())?;
    let mut fit = Vec::new();
    let remaining = RdoProfile { max_err_pt: profile.max_err_pt - allowance, ..profile };
    super::rdo_fit::append_fitted_2d(&mut fit, &points, closed, remaining);
    Ok(fit)
}

fn cost(cmds: &[PathCmd]) -> usize {
    cmds.iter()
        .map(|c| match c {
            CubicTo { .. } => 3,
            QuadTo { .. } => 2,
            _ => 1,
        })
        .sum()
}

pub fn simplify(input: &Path2DItem, profile: RdoProfile, b: &mut Budget) -> Result<Option<Path2DItem>> {
    if profile.max_err_pt == 0. {
        return Ok(None);
    }
    let mut cmds = b.vector("simplified path", input.cmds.len())?;
    for part in input.cmds.chunk_by(|_, next| !matches!(next, MoveTo { .. })) {
        if part.len() <= 2 || part.iter().any(|c| matches!(c, ArcTo { .. })) {
            cmds.extend_from_slice(part);
            continue;
        }
        let mark = b.mark();
        let fit = fit_subpath(part, profile, b)?;
        if fit.len() >= 2 && cost(&fit) <= cost(part) {
            cmds.extend(fit);
        } else {
            cmds.extend_from_slice(part);
        }
        b.release_to(mark);
    }
    Ok((cmds != input.cmds).then(|| Path2DItem {
        cmds,
        fill: None,
        stroke: input.stroke.clone(),
        fill_rule: input.fill_rule,
        dash_offset_pt: input.dash_offset_pt,
    }))
}
