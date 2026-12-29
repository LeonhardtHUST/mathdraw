//! Scalar fields on visible cells. Each threshold belongs to one ordered band family.
use super::rdo_fit::{append_fitted_2d, RdoProfile};
use super::{budget::bytes, Budget, Error, Result};
use glam::DVec2 as V;
use mathdraw_core::tolerance::transform as tol;
use mathdraw_core::{
    Band, ColorRgba, FillRule, Ink, Paint, PaintGroup, Path2DItem, PathCmd, ProjectedTri2D, Source, StrokeStyle,
};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// Scalar projection axis used to convert RGB vertex colors into a 1D field.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind")]
pub enum ScalarChannel {
    /// Use the principal RGB axis only above the requested variance ratio.
    AutoPca { min_variance_ratio: f64 },
    /// Rec.709 luminance (`0.2126 R + 0.7152 G + 0.0722 B`).
    Luminance,
    /// HSV hue in `[0, 1)`.
    Hue,
}

/// Scalar intervals, their minimum area in square points and the shared boundary profile.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct IsoBandSpec {
    pub bands: usize,
    pub gamma: f64,
    pub channel: ScalarChannel,
    pub min_area_pt2: f64,
    pub rdo: RdoProfile,
}

/// A family of iso-lines with an optional base fill.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ContourSpec {
    pub levels: usize,
    pub gamma: f64,
    pub channel: ScalarChannel,
    pub stroke: StrokeStyle,
    #[serde(default)]
    pub base_fill: Option<ColorRgba>,
    #[serde(default)]
    pub rdo: Option<RdoProfile>,
}

#[derive(Clone, Copy)]
pub(super) enum Field<'a> {
    Bands(&'a IsoBandSpec),
    Contours(&'a ContourSpec),
}

impl Field<'_> {
    fn channel(self) -> ScalarChannel {
        match self {
            Self::Bands(s) => s.channel,
            Self::Contours(s) => s.channel,
        }
    }
    pub fn validate(self) -> Result<()> {
        let (levels, gamma) = match self {
            Self::Bands(spec) => {
                if !spec.min_area_pt2.is_finite() || spec.min_area_pt2 < 0. {
                    return Err(Error::invalid("invalid band area"));
                }
                spec.rdo.validate()?;
                (spec.bands, spec.gamma)
            }
            Self::Contours(spec) => {
                if let Some(p) = spec.rdo {
                    p.validate()?;
                }
                super::paths::validate_pen(&spec.stroke)?;
                if let Some(fill) = spec.base_fill {
                    super::paths::validate_color(fill)?;
                }
                (spec.levels, spec.gamma)
            }
        };
        if levels == 0 || !gamma.is_finite() || gamma <= 0. {
            return Err(Error::invalid("levels and gamma must be positive and finite"));
        }
        if let ScalarChannel::AutoPca { min_variance_ratio } = self.channel() {
            if !(0.0..=1.0).contains(&min_variance_ratio) {
                return Err(Error::invalid("AutoPca variance ratio must be in [0,1]"));
            }
        }
        Ok(())
    }
}

struct ScalarTri {
    p: [V; 3],
    s: [f64; 3],
    c: [ColorRgba; 3],
    s_min: f64,
    s_max: f64,
}

type Key = [u64; 2];

// The shared edge interpolator is canonical. A proximity grid would
// connect different contours, or erase a segment shorter than its cell.
fn key(v: V) -> Key {
    v.to_array().map(|c| if c == 0. { 0 } else { c.to_bits() })
}

fn luminance(c: ColorRgba) -> f64 {
    0.2126 * f64::from(c.r) + 0.7152 * f64::from(c.g) + 0.0722 * f64::from(c.b)
}

fn rgb_hue(c: ColorRgba) -> f64 {
    let (r, g, b) = (f64::from(c.r), f64::from(c.g), f64::from(c.b));
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let d = max - min;
    if d < tol::RGB_CHROMA_MIN {
        return 0.0;
    }
    let h = if (max - r).abs() < tol::RGB_CHANNEL_TIE_EPS {
        ((g - b) / d) % 6.0
    } else if (max - g).abs() < tol::RGB_CHANNEL_TIE_EPS {
        (b - r) / d + 2.0
    } else {
        (r - g) / d + 4.0
    };
    (h / 6.0).rem_euclid(1.0)
}

fn pca_axis(tris: &[ProjectedTri2D], min_ratio: f64) -> Result<(nalgebra::Vector3<f64>, nalgebra::Vector3<f64>)> {
    use nalgebra::{Matrix3, Vector3};
    let samples = tris.iter().flat_map(|t| t.vertex_colors).map(rgb);
    let mean = samples.clone().sum::<Vector3<f64>>() / ((tris.len() as f64) * 3.);
    let covariance = samples.fold(Matrix3::zeros(), |acc, c| {
        let d = c - mean;
        acc + d * d.transpose()
    });
    let light = Vector3::new(0.2126, 0.7152, 0.0722);
    let trace = covariance.trace();
    if trace < tol::PCA_TRACE_MIN {
        return Ok((mean, light));
    }
    let eig = covariance.symmetric_eigen();
    let i = eig.eigenvalues.imax();
    let measured = (eig.eigenvalues[i] / trace).clamp(0., 1.);
    if measured < min_ratio {
        return Err(Error::new(
            "SCALAR_VARIANCE_TOO_LOW",
            format!("AutoPca requires {min_ratio}, measured {measured}"),
        ));
    }
    let axis = eig.eigenvectors.column(i).into_owned();
    Ok((mean, if light.dot(&axis) < 0. { -axis } else { axis }))
}

fn rgb(c: ColorRgba) -> nalgebra::Vector3<f64> {
    nalgebra::Vector3::new(c.r.into(), c.g.into(), c.b.into())
}

fn build_scalar_tris(
    tris: &[ProjectedTri2D],
    channel: ScalarChannel,
    budget: &mut Budget,
) -> Result<(Vec<ScalarTri>, [f64; 2])> {
    let pca = match channel {
        ScalarChannel::AutoPca { min_variance_ratio } => Some(pca_axis(tris, min_variance_ratio)?),
        _ => None,
    };
    let mut raw = budget.vector::<ScalarTri>("scalar samples", tris.len())?;
    let (mut gmin, mut gmax) = (f64::INFINITY, f64::NEG_INFINITY);
    for tri in tris {
        let (pts, cols) = (tri.p, tri.vertex_colors);
        let area2 = (pts[1] - pts[0]).perp_dot(pts[2] - pts[0]);
        if area2.abs() < tol::SCALAR_SPAN_MIN {
            continue;
        }
        let (p, c) = if area2 > 0.0 { (pts, cols) } else { ([pts[0], pts[2], pts[1]], [cols[0], cols[2], cols[1]]) };
        let s = c.map(|col| match channel {
            ScalarChannel::AutoPca { .. } => {
                let (m, ax) = pca.unwrap();
                (rgb(col) - m).dot(&ax)
            }
            ScalarChannel::Luminance => luminance(col),
            ScalarChannel::Hue => rgb_hue(col),
        });
        for &sv in &s {
            gmin = gmin.min(sv);
            gmax = gmax.max(sv);
        }
        raw.push(ScalarTri { p, s, c: c.map(|col| col.with_alpha(1.)), s_min: 0., s_max: 0. });
    }
    let span = gmax - gmin;
    for t in &mut raw {
        t.s = t.s.map(|v| if span > tol::ISO_WEIGHT_MIN { ((v - gmin) / span).clamp(0., 1.) } else { 0. });
        t.s_min = t.s[0].min(t.s[1]).min(t.s[2]);
        t.s_max = t.s[0].max(t.s[1]).max(t.s[2]);
    }
    Ok((raw, [gmin, gmax]))
}

// A topological corner may carry several nearby light samples from its
// incident faces. The midrange minimizes the worst scalar change and is
// independent of the number of triangles used to tessellate each face.
fn share_band_samples(field: &mut [ScalarTri], levels: &[f64]) {
    let step = levels.windows(2).map(|pair| pair[1] - pair[0]).fold(1., f64::min);
    let key = |p: V| p.to_array().map(f64::to_bits);
    let mut ranges = HashMap::new();
    for t in field.iter() {
        for (p, value) in t.p.into_iter().zip(t.s) {
            let (lo, hi) = ranges.entry(key(p)).or_insert((value, value));
            *lo = lo.min(value);
            *hi = hi.max(value);
        }
    }
    for t in field {
        for (p, value) in t.p.into_iter().zip(&mut t.s) {
            let (lo, hi) = ranges[&key(p)];
            if hi - lo <= step * tol::ISO_SAMPLE_SPREAD {
                *value = lo.midpoint(hi);
            }
        }
        t.s_min = t.s[0].min(t.s[1]).min(t.s[2]);
        t.s_max = t.s[0].max(t.s[1]).max(t.s[2]);
    }
}

fn lerp_iso(p0: V, p1: V, s0: f64, s1: f64, level: f64) -> V {
    let (a, b, sa, sb) = if (p0.x, p0.y) <= (p1.x, p1.y) { (p0, p1, s0, s1) } else { (p1, p0, s1, s0) };
    if level == sa {
        return a;
    }
    if level == sb {
        return b;
    }
    let d = sb - sa;
    let t = if d.abs() > tol::ISO_STEP_EPS { ((level - sa) / d).clamp(0.0, 1.0) } else { 0.5 };
    a + (b - a) * t
}

fn push_tri_above_poly(tri: &ScalarTri, level: f64, polys: &mut Vec<Vec<[f64; 2]>>) {
    if tri.s_max < level {
        return;
    }
    if tri.s_min >= level {
        polys.push(vec![[tri.p[0].x, tri.p[0].y], [tri.p[1].x, tri.p[1].y], [tri.p[2].x, tri.p[2].y]]);
        return;
    }
    let mut ring = Vec::with_capacity(4);
    for i in 0..3 {
        let j = (i + 1) % 3;
        let (in_i, in_j) = (tri.s[i] >= level, tri.s[j] >= level);
        if in_i {
            ring.push([tri.p[i].x, tri.p[i].y]);
        }
        if in_i != in_j {
            let p = lerp_iso(tri.p[i], tri.p[j], tri.s[i], tri.s[j], level);
            ring.push([p.x, p.y]);
        }
    }
    if ring.len() >= 3 {
        polys.push(ring);
    }
}

fn union_level_loops(stri: &[ScalarTri], level: f64, profile: Option<RdoProfile>, min_area: f64) -> Vec<Vec<V>> {
    let mut polys = Vec::with_capacity(stri.len());
    for t in stri {
        push_tri_above_poly(t, level, &mut polys);
    }
    if polys.is_empty() {
        return Vec::new();
    }
    let radius = profile.map_or(0., |p| p.qp_pt.min(p.max_err_pt) * tol::ISO_CLOSING_FRACTION);
    let reg = mathdraw_core::region2::union_rings_2d(&polys, radius);
    let mut loops = Vec::with_capacity(reg.components.len() * 2);
    for comp in reg.components {
        // A small island inherits the colour underneath as a unit. Its
        // holes cannot be painted without the outer boundary.
        if min_area > 0. && comp.signed_area() < min_area {
            continue;
        }
        loops.push(comp.outer.into_iter().map(|p| V::new(p[0], p[1])).collect());
        for hole in comp.holes {
            loops.push(hole.into_iter().map(|p| V::new(p[0], p[1])).collect());
        }
    }
    loops
}

fn band_color(tris: &[ScalarTri], lo: f64, hi: f64) -> ColorRgba {
    let mid = 0.5 * (lo + hi.min(1.0));
    let bw = (hi - lo).max(tol::ISO_COLOR_KERNEL_MIN);
    let inv_bw = 1.0 / bw;
    let (mut sr, mut sg, mut sb, mut sa, mut wsum) = (0.0, 0.0, 0.0, 0.0, 0.0);
    for t in tris {
        let area = (t.p[1] - t.p[0]).perp_dot(t.p[2] - t.p[0]).abs().max(tol::ISO_BOUNDARY_EPS);
        for k in 0..3 {
            let z = (t.s[k] - mid) * inv_bw;
            let w = area * (-0.5 * z * z).exp();
            let c = t.c[k];
            sr += w * f64::from(c.r);
            sg += w * f64::from(c.g);
            sb += w * f64::from(c.b);
            sa += w * f64::from(c.a);
            wsum += w;
        }
    }
    if wsum <= tol::ISO_WEIGHT_MIN {
        return tris[0].c[0];
    }
    ColorRgba::new((sr / wsum) as f32, (sg / wsum) as f32, (sb / wsum) as f32, (sa / wsum) as f32)
}

fn band(field: &[ScalarTri], levels: &[f64], k: usize, spec: &IsoBandSpec, range: [f64; 2]) -> Option<Band> {
    let (lo, hi) = (levels[k], levels[k + 1]);
    let mut cmds = Vec::new();
    let min_area = if k == 0 { 0. } else { spec.min_area_pt2 };
    for ring in union_level_loops(field, lo, Some(spec.rdo), min_area) {
        super::rdo_fit::append_boundary(&mut cmds, &ring, spec.rdo);
    }
    if cmds.is_empty() {
        return None;
    }
    let color = band_color(field, lo, hi);
    let path = Path2DItem { cmds, fill: Some(color), fill_rule: FillRule::NonZero, stroke: None, dash_offset_pt: 0. };
    let in_units = |t| range[0] + t * (range[1] - range[0]);
    Some(Band { level: k, levels: spec.bands, range: [in_units(lo), in_units(hi)], path })
}

pub(super) struct Levels<'a> {
    pub budget: &'a mut Budget,
    pub threads: usize,
    pub visibility: usize,
}

impl Levels<'_> {
    pub fn apply(&mut self, ink: &Ink, source: &Source, field: Field<'_>) -> Result<Vec<Paint>> {
        let (tris, alpha) = match ink {
            Ink::Surface(sheet) => (sheet.triangles(), Some(sheet.alpha())),
            Ink::Triangles(ts) => (ts.as_slice(), None),
            _ => return Err(Error::invalid("scalar operations require a native mesh")),
        };
        let mut out = Vec::new();
        let blocks = tris.chunk_by(|a, b| alpha.is_some() || a.vertex_colors[0].a == b.vertex_colors[0].a);
        for block in blocks {
            let opacity = alpha.unwrap_or(block[0].vertex_colors[0].a);
            if alpha.is_none() && block.iter().any(|t| t.vertex_colors.iter().any(|c| c.a != opacity)) {
                return Err(Error::invalid("a scalar region requires constant opacity per facet"));
            }
            if opacity <= 0. {
                continue;
            }
            self.layers(&mut out, source, block, opacity, field)?;
        }
        Ok(out)
    }

    fn layers(
        &mut self,
        out: &mut Vec<Paint>,
        source: &Source,
        tris: &[ProjectedTri2D],
        alpha: f32,
        field: Field<'_>,
    ) -> Result<()> {
        use mathdraw_core::scene::{facet_layers, visible_sheet};
        let mark = self.budget.mark();
        self.budget.check("coverage", bytes::<ProjectedTri2D>(tris.len())?)?;
        let limit = self.visibility.min(self.budget.remaining());
        let layers = if alpha < 1. { facet_layers(tris, limit) } else { visible_sheet(tris, limit).map(|t| vec![t]) }
            .map_err(|e| match e {
            mathdraw_core::RenderError::VisibilityBudgetExceeded { .. } if limit == self.visibility => {
                Error::new("VISIBILITY_BUDGET_EXCEEDED", e.to_string())
            }
            mathdraw_core::RenderError::VisibilityBudgetExceeded { .. } => Error::budget(e.to_string()),
            _ => Error::invalid(e.to_string()),
        })?;
        for layer in &layers {
            self.budget.array::<ProjectedTri2D>("coverage cells", layer.capacity())?;
        }
        let start = out.len();
        for layer in layers.into_iter().filter(|ts| !ts.is_empty()) {
            let (mut cells, range) = build_scalar_tris(&layer, field.channel(), self.budget)?;
            if cells.is_empty() {
                continue;
            }
            let items = match field {
                Field::Bands(spec) => self.bands(&mut cells, spec, range, source)?,
                Field::Contours(spec) => self.contours(&cells, spec, source)?,
            };
            if items.is_empty() {
                continue;
            }
            if alpha < 1. {
                out.push(Paint::group(alpha, PaintGroup::new(items)));
            } else {
                out.extend(items);
            }
        }
        self.budget.release_to(mark);
        for item in &out[start..] {
            super::paths::charge_paint(self.budget, item)?;
        }
        Ok(())
    }

    fn bands(
        &mut self,
        cells: &mut [ScalarTri],
        spec: &IsoBandSpec,
        range: [f64; 2],
        source: &Source,
    ) -> Result<Vec<Paint>> {
        let n = if range[1] - range[0] <= tol::ISO_WEIGHT_MIN { 1 } else { spec.bands };
        let mut levels =
            self.budget.vector("thresholds", n.checked_add(1).ok_or_else(|| Error::budget("level count overflow"))?)?;
        levels.extend((0..=n).map(|k| (k as f64 / n as f64).powf(spec.gamma)));
        if spec.rdo.qp_pt > 0. && spec.rdo.max_err_pt > 0. {
            let temp = bytes::<[(V, [f64; 2]); 3]>(cells.len())?;
            self.budget.transient("shared scalar corners", temp)?;
            share_band_samples(cells, &levels);
        }
        let built = self.map_levels(
            0..n,
            cells.len(),
            |k| band(cells, &levels, k, spec, range),
            |b| b.as_ref().map_or(0, |b| b.path.cmds.capacity()),
        )?;
        let bands: Vec<_> = built.into_iter().flatten().collect();
        Ok(if bands.is_empty() { vec![] } else { vec![Paint::new(source.clone(), Ink::Bands(bands.into()))] })
    }

    fn map_levels<T: Send>(
        &mut self,
        range: std::ops::Range<usize>,
        cells: usize,
        render: impl Fn(usize) -> T + Sync,
        commands: impl Fn(&T) -> usize,
    ) -> Result<Vec<T>> {
        let mut out = self.budget.vector("ordered levels", range.len())?;
        if range.is_empty() {
            return Ok(out);
        }
        let scratch = bytes::<(Vec<[f64; 2]>, [V; 4], [PathCmd; 4])>(cells)?;
        self.budget.check("threshold workspace", scratch)?;
        let workers = self.threads.min(range.len()).min(self.budget.remaining() / scratch.max(1)).max(1);
        let stop = range.end;
        let render = &render;
        for start in range.step_by(workers) {
            let end = (stop - start).min(workers);
            let mark = self.budget.mark();
            self.budget.charge(
                "threshold workers",
                scratch.checked_mul(end).ok_or_else(|| Error::budget("worker size overflow"))?,
            )?;
            let offset = out.len();
            if end == 1 {
                out.push(render(start));
            } else {
                std::thread::scope(|scope| {
                    let handles = (start..start + end).map(|k| scope.spawn(move || render(k))).collect::<Vec<_>>();
                    for h in handles {
                        out.push(h.join().expect("level worker panicked"));
                    }
                });
            }
            self.budget.release_to(mark);
            for result in &out[offset..] {
                self.budget.array::<PathCmd>("threshold paths", commands(result))?;
            }
        }
        Ok(out)
    }
}

fn tri_iso_segment(t: &ScalarTri, level: f64) -> Option<(V, V)> {
    if t.s_min >= level || t.s_max < level {
        return None;
    }
    let mut pts = [V::ZERO; 2];
    let mut n = 0usize;
    for i in 0..3 {
        let j = (i + 1) % 3;
        if (t.s[i] >= level) != (t.s[j] >= level) && n < 2 {
            pts[n] = lerp_iso(t.p[i], t.p[j], t.s[i], t.s[j], level);
            n += 1;
        }
    }
    (n == 2 && pts[0] != pts[1]).then_some((pts[0], pts[1]))
}

fn chain_polylines(segs: Vec<(V, V)>) -> Vec<(Vec<V>, bool)> {
    let mut adj: HashMap<Key, Vec<(usize, V)>> = HashMap::new();
    let mut used = vec![false; segs.len()];
    let mut edges = std::collections::HashSet::new();
    for (i, &(a, b)) in segs.iter().enumerate() {
        let (x, y) = (key(a), key(b));
        if !edges.insert((x.min(y), x.max(y))) {
            used[i] = true;
            continue;
        }
        adj.entry(x).or_default().push((i, b));
        adj.entry(y).or_default().push((i, a));
    }
    let mut out = Vec::new();
    for (i, (a, b)) in segs.into_iter().enumerate() {
        if used[i] {
            continue;
        }
        used[i] = true;
        let mut chain = vec![b, a];
        extend_end(&mut chain, &adj, &mut used);
        chain.reverse();
        extend_end(&mut chain, &adj, &mut used);
        let closed = chain.first() == chain.last();
        out.push((chain, closed));
    }
    out
}

fn extend_end(chain: &mut Vec<V>, adj: &HashMap<Key, Vec<(usize, V)>>, used: &mut [bool]) {
    loop {
        let incident = &adj[&key(*chain.last().unwrap())];
        if incident.len() != 2 {
            break;
        }
        let Some(&(i, next)) = incident.iter().find(|(i, _)| !used[*i]) else { break };
        used[i] = true;
        chain.push(next);
    }
}

fn extract_contour_level(
    stri: &[ScalarTri],
    k: usize,
    levels: usize,
    gamma: f64,
    rdo: Option<RdoProfile>,
) -> Vec<PathCmd> {
    let lv = (k as f64 / levels as f64).powf(gamma);
    let segs: Vec<(V, V)> = stri.iter().filter_map(|t| tri_iso_segment(t, lv)).collect();
    let mut cmds = Vec::new();
    for (pts, closed) in chain_polylines(segs) {
        append_poly_cmds(&mut cmds, &pts, closed, rdo);
    }
    cmds
}

impl Levels<'_> {
    fn contours(&mut self, stri: &[ScalarTri], spec: &ContourSpec, source: &Source) -> Result<Vec<Paint>> {
        let mut nodes = Vec::new();
        if let Some(fill) = spec.base_fill {
            let mut cmds = Vec::new();
            for ring in union_level_loops(stri, 0.0, spec.rdo, 0.) {
                append_poly_cmds(&mut cmds, &ring, true, spec.rdo);
            }
            if !cmds.is_empty() {
                nodes.push(Paint::new(
                    source.clone(),
                    Ink::Path(
                        Path2DItem {
                            cmds,
                            fill: Some(fill),
                            fill_rule: FillRule::NonZero,
                            stroke: None,
                            dash_offset_pt: 0.0,
                        }
                        .into(),
                    ),
                ));
            }
        }
        let strokes = self.map_levels(
            1..spec.levels,
            stri.len(),
            |k| extract_contour_level(stri, k, spec.levels, spec.gamma, spec.rdo),
            Vec::capacity,
        )?;
        let stroke_cmds: Vec<_> = strokes.into_iter().flatten().collect();
        if !stroke_cmds.is_empty() {
            nodes.push(Paint::new(
                source.clone(),
                Ink::Path(
                    Path2DItem {
                        cmds: stroke_cmds,
                        fill: None,
                        fill_rule: FillRule::NonZero,
                        stroke: Some(spec.stroke.clone()),
                        dash_offset_pt: 0.0,
                    }
                    .into(),
                ),
            ));
        }
        Ok(nodes)
    }
}

fn append_poly_cmds(out: &mut Vec<PathCmd>, pts: &[V], closed: bool, rdo: Option<RdoProfile>) {
    if let Some(prof) = rdo {
        append_fitted_2d(out, pts, closed, prof);
        return;
    }
    if pts.len() < 2 {
        return;
    }
    out.push(PathCmd::MoveTo { x: pts[0].x, y: pts[0].y });
    for &p in &pts[1..] {
        out.push(PathCmd::LineTo { x: p.x, y: p.y });
    }
    if closed {
        out.push(PathCmd::Close);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_level_graph_neither_bridges_a_gap_nor_chooses_a_branch() {
        let gap = chain_polylines(vec![(V::ZERO, V::X), (V::new(1.01, 0.), V::X * 2.)]);
        assert_eq!(gap.len(), 2);
        let star = chain_polylines(vec![(V::ZERO, V::X), (-V::X, V::ZERO), (V::ZERO, V::Y)]);
        assert_eq!(star.len(), 3);
        assert!(star.iter().all(|(p, c)| p.len() == 2 && !c));
    }

    #[test]
    fn opposite_faces_share_the_same_threshold_vertex_even_at_an_endpoint() {
        let a = V::new(-2., 123.);
        let b = V::new(0.02, 0.19);
        assert_eq!(lerp_iso(a, b, 0., 1., 1.), b);
        assert_eq!(lerp_iso(a, b, 0., 1., 0.37), lerp_iso(b, a, 1., 0., 0.37));
    }
}
