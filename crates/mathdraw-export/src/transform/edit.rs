//! Validate a complete batch, propagate dash lengths in source order, then
//! materialize the edits at their original positions in the paint tree.
use super::{paths, Budget, Content, Error, PaintView, Result};
use glam::DVec2 as V;
use mathdraw_core::{
    contour_path, Band, Endpoint, FillRule, Ink, LineCap, LineJoin, Paint, PaintGroup, Path2DItem, PathCmd, StrokeTrace,
};
use serde::{Deserialize, Serialize};
use std::sync::Arc;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", deny_unknown_fields)]
pub enum Edit {
    Keep,
    Replace { paths: Vec<Path2DItem> },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Reply {
    pub id: usize,
    pub edit: Edit,
}

fn check(view: &PaintView, edit: &Edit, b: &mut Budget) -> Result<()> {
    let Edit::Replace { paths } = edit else { return Ok(()) };
    b.array::<Path2DItem>("returned paths", paths.capacity())?;
    for p in paths {
        paths::charge_path(b, p)?;
        paths::validate_path(p)?;
        if p.dash_offset_pt != 0. && !view.path().is_some_and(|s| p.dash_offset_pt == s.dash_offset_pt) {
            return Err(Error::edit("the original dash phase belongs to the source"));
        }
    }
    Ok(())
}

pub(super) fn validate(views: &[PaintView], replies: Vec<Reply>, b: &mut Budget) -> Result<Vec<Edit>> {
    if replies.len() != views.len() {
        return Err(Error::edit(format!("expected {} edits, got {}", views.len(), replies.len())));
    }
    let mut slots = b.vector("reply slots", views.len())?;
    slots.resize_with(views.len(), || None);
    for reply in replies {
        let slot = slots.get_mut(reply.id).ok_or_else(|| Error::edit("unknown position"))?;
        if slot.is_some() {
            return Err(Error::edit(format!("duplicate position {}", reply.id)));
        }
        let view = &views[reply.id];
        check(view, &reply.edit, b)
            .map_err(|e| e.context(format!("panel {:?} {:?} item {}", view.panel, view.source, view.id)))?;
        *slot = Some(reply.edit);
    }
    Ok(slots.into_iter().flatten().collect())
}

/// Lanes are independent. Returning to an unselected or omitted interval
/// resumes at the original phase, even when draw order differs from arc order.
pub(super) fn phases(views: &[PaintView], edits: &mut [Edit], b: &mut Budget) -> Result<()> {
    let mut order = b.vector("stroke order", views.len())?;
    order.extend(views.iter().filter(|v| v.form == super::Form::Stroke));
    let key = |v: &PaintView| v.stroke_id;
    order.sort_unstable_by(|a, b| {
        (&a.panel, &a.stack, key(a))
            .cmp(&(&b.panel, &b.stack, key(b)))
            .then_with(|| a.arc[0].total_cmp(&b.arc[0]))
            .then(a.id.cmp(&b.id))
    });
    let mut last: Option<&PaintView> = None;
    let mut lanes: Vec<f64> = vec![];
    for v in order {
        let Edit::Replace { paths } = &mut edits[v.id] else {
            last = None;
            continue;
        };
        let contiguous = last.is_some_and(|p| {
            p.panel == v.panel
                && p.stack == v.stack
                && p.source == v.source
                && p.stroke_id == v.stroke_id
                && p.end == Endpoint::Join
                && v.start == Endpoint::Join
                && (p.arc[1] - v.arc[0]).abs() <= mathdraw_core::ScreenTolerancePt::CONTOUR_SNAP_PT
        });
        let offset = f64::from(v.path().unwrap().dash_offset_pt);
        if !contiguous {
            lanes.clear();
        }
        lanes.resize(paths.len(), offset);
        for (p, lane) in paths.iter_mut().zip(&mut lanes) {
            if p.stroke.is_none() {
                *lane = f64::NAN;
                continue;
            }
            if lane.is_nan() {
                *lane = offset;
            }
            p.dash_offset_pt = *lane as f32;
            *lane += paths::length(&p.cmds);
            if !lane.is_finite() || !p.dash_offset_pt.is_finite() {
                return Err(Error::invalid("nonfinite stroke length"));
            }
        }
        last = Some(v);
    }
    Ok(())
}

fn unsafe_ink(why: &str) -> Error {
    Error::new("UNSAFE_STROKE_EXPANSION", why)
}
fn protected(e: Endpoint) -> bool {
    !matches!(e, Endpoint::Natural | Endpoint::Closed)
}

fn ends(p: &Path2DItem) -> Option<[V; 2]> {
    let a = paths::end_point(p.cmds.first()?)?;
    let b = paths::end_point(p.cmds.last()?).unwrap_or(a);
    Some([a, b])
}

fn reach(path: &Path2DItem) -> f64 {
    let Some(pen) = &path.stroke else { return 0. };
    let cap = if pen.line_cap == LineCap::Square { std::f64::consts::SQRT_2 } else { 1. };
    let join = if pen.line_join == LineJoin::Miter { f64::from(pen.miter_limit) } else { 1. };
    cap.max(join) * f64::from(pen.width_pt)
}

// A Bezier is in the convex hull of its controls. Include controls rather
// than just knots, both for the endpoint tangent and the extent of the ink.
fn hull(p: &Path2DItem) -> Vec<V> {
    let mut points = Vec::new();
    for c in mathdraw_core::flatten_cmd_to_pdf_ops(&p.cmds) {
        if let PathCmd::CubicTo { x1, y1, x2, y2, .. } = c {
            points.extend([V::new(x1, y1), V::new(x2, y2)]);
        }
        points.extend(paths::end_point(&c));
    }
    points
}

fn outward(points: &[V], i: usize) -> Result<V> {
    let mut iter = points.iter().copied();
    let next = |it: &mut std::iter::Copied<std::slice::Iter<V>>| if i == 0 { it.next() } else { it.next_back() };
    if let Some(tip) = next(&mut iter) {
        while let Some(q) = next(&mut iter) {
            if let Some(dir) = (tip - q).try_normalize() {
                return Ok(dir);
            }
        }
    }
    Err(unsafe_ink("missing tangent at a protected endpoint"))
}

fn contained_cap(before: &Path2DItem, after: &Path2DItem) -> bool {
    let (Some(a), Some(b)) = (&before.stroke, &after.stroke) else { return false };
    after.fill.is_none()
        && a.line_cap == LineCap::Round
        && b.line_cap == LineCap::Round
        && b.line_join == LineJoin::Round
        && b.width_pt <= a.width_pt
}

fn ink_clip(
    v: &PaintView,
    t: &StrokeTrace,
    paths: &[Path2DItem],
    vp: (f64, f64),
    budget: &mut Budget,
) -> Result<Option<(Vec<PathCmd>, FillRule)>> {
    let original = match &v.content {
        Content::Band(b) => return Ok(Some((paths::region_path(&b.regions), b.rule))),
        Content::Path(p) => p,
    };
    let pins = [v.start, v.end].map(protected);
    let contacts = t.limits.contacts.as_slice();
    if !pins.contains(&true) && contacts.is_empty() {
        return Ok(None);
    }
    let tips = ends(original).ok_or_else(|| unsafe_ink("stroke has no endpoints"))?;
    let mut bound = reach(original);
    let controls = hull(original);
    let mut sections = vec![];
    for path in paths {
        let ends = ends(path).ok_or_else(|| unsafe_ink("replacement has no endpoints"))?;
        let width = reach(path);
        if original.cmds == path.cmds && width <= reach(original) && path.fill.is_none() {
            continue;
        }
        let geometry = hull(path);
        let motion = paths::motion(&original.cmds, &path.cmds, width, budget)?;
        bound = bound.max(width + motion);
        for i in 0..2 {
            if !pins[i] {
                continue;
            }
            let tip = tips[i];
            if ends[i] != tip {
                return Err(unsafe_ink("replacement moved a protected endpoint"));
            }
            // A change of paint slot keeps the following segment. Its
            // endpoint is pinned, but no part of the line was omitted.
            if [v.start, v.end][i] == Endpoint::Join {
                continue;
            }
            let dir = outward(&controls, i)?;
            // A disk-swept centreline behind the original end plane has
            // exactly the original cap allowance, even after resampling.
            if contained_cap(original, path) && geometry.iter().all(|p| (*p - tip).dot(dir) <= 0.) {
                continue;
            }
            sections.push((tip, dir));
        }
    }
    if !bound.is_finite() {
        return Err(unsafe_ink("unbounded stroke footprint"));
    }
    Ok(t.limits.clip(bound, vp, &sections).map(|c| (contour_path(&c), FillRule::EvenOdd)))
}

pub(super) fn materialize(
    v: &PaintView,
    t: &StrokeTrace,
    edit: Edit,
    vp: (f64, f64),
    native: bool,
    budget: &mut Budget,
) -> Result<Vec<Paint>> {
    let mut paths = match edit {
        Edit::Keep => {
            let item = kept(v, t);
            let clip = if t.limits.contacts.is_empty() { None } else { ink_clip(v, t, &[], vp, budget)? };
            return Ok(clipped(vec![item], clip));
        }
        Edit::Replace { paths } => paths,
    };
    if paths.is_empty() {
        return Ok(vec![]);
    }
    let clip = ink_clip(v, t, &paths, vp, budget)?;
    let mut items = vec![];
    for (i, path) in paths.drain(..).enumerate() {
        let stroke = path.stroke.is_some() && v.form == super::Form::Stroke;
        let mut p = Paint::new(if native { v.source.clone() } else { v.source.derived(i) }, Ink::Path(Arc::new(path)));
        if stroke {
            p.trace = Some(Arc::new(t.clone()));
        }
        items.push(p);
    }
    Ok(clipped(items, clip))
}

fn clipped(items: Vec<Paint>, clip: Option<(Vec<PathCmd>, FillRule)>) -> Vec<Paint> {
    match clip {
        Some((cmds, rule)) => vec![Paint::group(1., PaintGroup { clip: Some(cmds.into()), rule, items })],
        None => items,
    }
}

fn kept(v: &PaintView, t: &StrokeTrace) -> Paint {
    match &v.content {
        Content::Path(p) => {
            let mut item = Paint::new(v.source.clone(), Ink::Path(Arc::new(p.clone())));
            if p.stroke.is_some() {
                item.trace = Some(Arc::new(t.clone()));
            }
            item
        }
        Content::Band(b) => {
            let path = Path2DItem {
                cmds: paths::region_path(&b.regions),
                fill: Some(b.color),
                stroke: None,
                dash_offset_pt: 0.,
                fill_rule: b.rule,
            };
            let band = Band { level: b.level, levels: b.levels, range: b.range, path };
            Paint::new(v.source.clone(), Ink::Bands(vec![band].into()))
        }
    }
}
