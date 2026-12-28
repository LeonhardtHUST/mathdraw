//! Iso-band contour extraction (`TriIsoBands`) and iso-line extraction (`TriContourLines`)
//! over HLR-resolved 2D `DisplayTri` batches, with 1D RGB PCA safety guard and RDO curve fitting.

use std::collections::HashMap;

use glam::DVec2 as V;
use mathdraw_core::tolerance::transform as tol;
use mathdraw_core::{ColorRgba, FillRule, OverlayNode, Path2DItem, PathCmd, ProjectedTri2D, StrokeStyle};
use serde::{Deserialize, Serialize};

use super::rdo_fit::{append_fitted_2d, ring_area_2d, RdoProfile};
use super::TriVectorizeMode;

const EDGE_GRID: f64 = 32.0;
pub const MAX_ISO_LEVELS: usize = 512;
pub const MAX_ISO_WORK_BUDGET: usize = 16_000_000;

fn validate_channel(channel: ScalarChannel) -> Result<(), String> {
    if let ScalarChannel::AutoPca { min_variance_ratio } = channel {
        if !min_variance_ratio.is_finite() || !(0.0..=1.0).contains(&min_variance_ratio) {
            return Err(format!("invalid AutoPca min_variance_ratio {min_variance_ratio}: must be in [0, 1]"));
        }
    }
    Ok(())
}

pub fn validate_iso_band_spec(spec: &IsoBandSpec, tri_count: usize) -> Result<(), String> {
    if spec.bands == 0 {
        return Err("TriIsoBands requires bands >= 1 (got 0)".into());
    }
    if spec.bands > MAX_ISO_LEVELS {
        return Err(format!("TriIsoBands bands {} exceeds max {MAX_ISO_LEVELS}", spec.bands));
    }
    if !spec.gamma.is_finite() || spec.gamma <= 0.0 {
        return Err(format!("TriIsoBands gamma {} must be finite and > 0", spec.gamma));
    }
    if !spec.min_area_pt2.is_finite() || spec.min_area_pt2 < 0.0 {
        return Err(format!("TriIsoBands min_area_pt2 {} must be finite and >= 0", spec.min_area_pt2));
    }
    validate_channel(spec.channel)?;
    let work = tri_count.saturating_mul(spec.bands);
    if work > MAX_ISO_WORK_BUDGET {
        return Err(format!("TriIsoBands work {work} exceeds budget {MAX_ISO_WORK_BUDGET}"));
    }
    Ok(())
}

pub fn validate_contour_spec(spec: &ContourSpec, tri_count: usize) -> Result<(), String> {
    if spec.levels == 0 {
        return Err("TriContourLines requires levels >= 1 (got 0)".into());
    }
    if spec.levels > MAX_ISO_LEVELS {
        return Err(format!("TriContourLines levels {} exceeds max {MAX_ISO_LEVELS}", spec.levels));
    }
    if !spec.gamma.is_finite() || spec.gamma <= 0.0 {
        return Err(format!("TriContourLines gamma {} must be finite and > 0", spec.gamma));
    }
    validate_channel(spec.channel)?;
    let work = tri_count.saturating_mul(spec.levels);
    if work > MAX_ISO_WORK_BUDGET {
        return Err(format!("TriContourLines work {work} exceeds budget {MAX_ISO_WORK_BUDGET}"));
    }
    Ok(())
}

/// Scalar projection axis used to convert RGB vertex colors into a 1D field.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind")]
pub enum ScalarChannel {
    /// Use the principal RGB axis only above the requested variance ratio. Multicolour fields retain RGB.
    AutoPca { min_variance_ratio: f64 },
    /// Rec.709 luminance (`0.2126 R + 0.7152 G + 0.0722 B`).
    Luminance,
    /// HSV hue in `[0, 1)`.
    Hue,
}

/// Configuration for `TriVectorizeMode::IsoBands`.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct IsoBandSpec {
    pub bands: usize,
    pub gamma: f64,
    pub channel: ScalarChannel,
    pub min_area_pt2: f64,
    pub rdo: RdoProfile,
}

/// Configuration for `TriVectorizeMode::ContourLines`.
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

/// Oriented panel-space triangle with extracted per-vertex scalar in `[0, 1]`.
struct ScalarTri {
    p: [V; 3],
    s: [f64; 3],
    c: [ColorRgba; 3],
    s_min: f64,
    s_max: f64,
}

type Key = (i32, i32);

fn qkey(v: V) -> Key {
    ((v.x * EDGE_GRID).round() as i32, (v.y * EDGE_GRID).round() as i32)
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

fn pca_axis(tris: &[ProjectedTri2D], min_ratio: f64) -> Option<([f64; 3], [f64; 3])> {
    let n = (tris.len() * 3) as f64;
    if n < 3.0 {
        return None;
    }
    let mut mean = [0.0; 3];
    for tri in tris {
        for c in &tri.vertex_colors {
            mean[0] += f64::from(c.r);
            mean[1] += f64::from(c.g);
            mean[2] += f64::from(c.b);
        }
    }
    mean = [mean[0] / n, mean[1] / n, mean[2] / n];

    let mut cov = [[0.0; 3]; 3];
    for tri in tris {
        for c in &tri.vertex_colors {
            let d = [f64::from(c.r) - mean[0], f64::from(c.g) - mean[1], f64::from(c.b) - mean[2]];
            cov[0][0] += d[0] * d[0];
            cov[0][1] += d[0] * d[1];
            cov[0][2] += d[0] * d[2];
            cov[1][0] += d[1] * d[0];
            cov[1][1] += d[1] * d[1];
            cov[1][2] += d[1] * d[2];
            cov[2][0] += d[2] * d[0];
            cov[2][1] += d[2] * d[1];
            cov[2][2] += d[2] * d[2];
        }
    }
    let trace = cov[0][0] + cov[1][1] + cov[2][2];
    if trace < tol::PCA_TRACE_MIN {
        return Some((mean, [0.2126, 0.7152, 0.0722]));
    }
    let mut v = [0.57735, 0.57735, 0.57735];
    let mut lambda = 0.0;
    for _ in 0..16 {
        let mv = [
            cov[0][0] * v[0] + cov[0][1] * v[1] + cov[0][2] * v[2],
            cov[1][0] * v[0] + cov[1][1] * v[1] + cov[1][2] * v[2],
            cov[2][0] * v[0] + cov[2][1] * v[1] + cov[2][2] * v[2],
        ];
        let norm = (mv[0] * mv[0] + mv[1] * mv[1] + mv[2] * mv[2]).sqrt();
        if norm < tol::PCA_NORM_MIN {
            break;
        }
        v = [mv[0] / norm, mv[1] / norm, mv[2] / norm];
        lambda = norm;
    }
    if lambda / trace < min_ratio {
        return None;
    }
    if v[0] * 0.2126 + v[1] * 0.7152 + v[2] * 0.0722 < 0.0 {
        v = [-v[0], -v[1], -v[2]];
    }
    Some((mean, v))
}

fn build_scalar_tris(tris: &[ProjectedTri2D], channel: ScalarChannel) -> Option<Vec<ScalarTri>> {
    let pca = match channel {
        ScalarChannel::AutoPca { min_variance_ratio } => Some(pca_axis(tris, min_variance_ratio)?),
        _ => None,
    };
    let mut raw = Vec::with_capacity(tris.len());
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
                (f64::from(col.r) - m[0]) * ax[0]
                    + (f64::from(col.g) - m[1]) * ax[1]
                    + (f64::from(col.b) - m[2]) * ax[2]
            }
            ScalarChannel::Luminance => luminance(col),
            ScalarChannel::Hue => rgb_hue(col),
        });
        for &sv in &s {
            gmin = gmin.min(sv);
            gmax = gmax.max(sv);
        }
        raw.push((p, s, c));
    }
    let span = gmax - gmin;
    let inv = if span > tol::ISO_WEIGHT_MIN { 1.0 / span } else { 0.0 };
    let out = raw
        .into_iter()
        .map(|(p, s, c)| {
            let sn = s.map(|v| ((v - gmin) * inv).clamp(0.0, 1.0));
            let s_min = sn[0].min(sn[1]).min(sn[2]);
            let s_max = sn[0].max(sn[1]).max(sn[2]);
            ScalarTri { p, s: sn, c, s_min, s_max }
        })
        .collect();
    Some(out)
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

fn union_level_loops(stri: &[ScalarTri], level: f64, profile: Option<RdoProfile>) -> Vec<Vec<V>> {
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
        loops.push(comp.outer.into_iter().map(|p| V::new(p[0], p[1])).collect());
        for hole in comp.holes {
            loops.push(hole.into_iter().map(|p| V::new(p[0], p[1])).collect());
        }
    }
    loops
}

fn band_color(tris: &[ScalarTri], lo: f64, hi: f64) -> ColorRgba {
    let mid = 0.5 * (lo + hi.min(1.0));
    let bw = (hi - lo).max(0.04);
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

fn build_iso_band_node(stri: &[ScalarTri], levels: &[f64], k: usize, spec: &IsoBandSpec) -> Option<OverlayNode> {
    let bands = levels.len() - 1;
    let level = levels[k];
    let loops = union_level_loops(stri, level, Some(spec.rdo));
    let mut cmds = Vec::new();
    for ring in &loops {
        if ring_area_2d(ring) < spec.min_area_pt2 {
            continue;
        }
        append_fitted_2d(&mut cmds, ring, true, spec.rdo);
    }
    if cmds.is_empty() {
        return None;
    }
    let hi = if k + 1 == bands { 1.01 } else { levels[k + 1] };
    let col = band_color(stri, level, hi);
    Some(OverlayNode::Path(Path2DItem {
        cmds,
        fill: Some(col),
        fill_rule: FillRule::NonZero,
        stroke: None,
        dash_offset_pt: 0.0,
    }))
}

// Display events and overlay triangles use exactly the same coverage and
// scalar projection. Explicit raw meshes retain the original paint order.
pub(super) fn vectorize(
    tris: Vec<ProjectedTri2D>,
    mode: &TriVectorizeMode,
    limits: super::Limits,
) -> Result<Vec<OverlayNode>, String> {
    super::validate_tri_mode(mode, tris.len())?;
    if tris.is_empty() {
        return Ok(Vec::new());
    }
    let channel = match mode {
        TriVectorizeMode::KeepRaw => return Ok(vec![OverlayNode::TriBatch(tris)]),
        TriVectorizeMode::IsoBands(iso) => iso.channel,
        TriVectorizeMode::ContourLines(cl) => cl.channel,
    };
    let max_threads = limits.max_threads;
    let visible = mathdraw_core::scene::visible_sheet(&tris, limits.visibility_bytes).map_err(|err| err.to_string())?;
    if visible.is_empty() {
        return Ok(Vec::new());
    }
    let Some(mut field) = build_scalar_tris(&visible, channel) else {
        // A multicolour field rejected by AutoPca requires all RGB channels.
        return Ok(vec![OverlayNode::TriBatch(tris)]);
    };
    if field.is_empty() {
        return Ok(Vec::new());
    }
    Ok(match mode {
        TriVectorizeMode::IsoBands(iso) => bands(&mut field, iso, max_threads),
        TriVectorizeMode::ContourLines(cl) => contours(&field, cl, max_threads),
        TriVectorizeMode::KeepRaw => unreachable!(),
    })
}

fn bands(stri: &mut [ScalarTri], spec: &IsoBandSpec, max_threads: usize) -> Vec<OverlayNode> {
    let bands = spec.bands.max(1);
    let gamma = spec.gamma.max(0.05);
    let levels: Vec<f64> = (0..=bands).map(|k| (k as f64 / bands as f64).powf(gamma)).collect();
    if spec.rdo.qp_pt > 0. {
        share_band_samples(stri, &levels);
    }
    map_levels(0..bands, max_threads, |k| build_iso_band_node(stri, &levels, k, spec))
}

// Interleave expensive and cheap levels, then emit them in paint order.
fn map_levels<T: IntoIterator + Send>(
    range: std::ops::Range<usize>,
    max_threads: usize,
    render: impl Fn(usize) -> T + Sync,
) -> Vec<T::Item> {
    let workers = max_threads.min(range.len());
    if workers <= 1 {
        return range.flat_map(render).collect();
    }
    let render = &render;
    let mut results: Vec<_> = std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(workers);
        for start in range.start..range.start + workers {
            let levels = (start..range.end).step_by(workers);
            handles.push(scope.spawn(move || levels.map(|k| (k, render(k))).collect::<Vec<_>>()));
        }
        handles.into_iter().flat_map(|h| h.join().expect("level worker panicked")).collect()
    });
    results.sort_unstable_by_key(|(k, _)| *k);
    results.into_iter().flat_map(|(_, items)| items).collect()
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
    (n == 2 && qkey(pts[0]) != qkey(pts[1])).then_some((pts[0], pts[1]))
}

fn chain_polylines(segs: Vec<(V, V)>) -> Vec<(Vec<V>, bool)> {
    let mut adj: HashMap<Key, Vec<(usize, Key, V, V)>> = HashMap::new();
    for (idx, &(a, b)) in segs.iter().enumerate() {
        let (ka, kb) = (qkey(a), qkey(b));
        adj.entry(ka).or_default().push((idx, kb, a, b));
        adj.entry(kb).or_default().push((idx, ka, b, a));
    }
    let mut used = vec![false; segs.len()];
    let mut out = Vec::new();
    for start in 0..segs.len() {
        if used[start] {
            continue;
        }
        used[start] = true;
        let (a, b) = segs[start];
        let mut chain = vec![a, b];
        extend_end(&mut chain, &adj, &mut used);
        chain.reverse();
        extend_end(&mut chain, &adj, &mut used);
        let closed = chain.len() >= 3 && qkey(chain[0]) == qkey(*chain.last().unwrap());
        out.push((chain, closed));
    }
    out
}

fn extend_end(chain: &mut Vec<V>, adj: &HashMap<Key, Vec<(usize, Key, V, V)>>, used: &mut [bool]) {
    loop {
        let k = qkey(*chain.last().unwrap());
        let Some(cands) = adj.get(&k) else { break };
        let Some(&(idx, _, _, nb)) = cands.iter().find(|&&(i, ..)| !used[i]) else { break };
        used[idx] = true;
        chain.push(nb);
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

fn contours(stri: &[ScalarTri], spec: &ContourSpec, max_threads: usize) -> Vec<OverlayNode> {
    let mut nodes = Vec::new();
    if let Some(fill) = spec.base_fill {
        let mut cmds = Vec::new();
        for ring in union_level_loops(stri, 0.0, spec.rdo) {
            append_poly_cmds(&mut cmds, &ring, true, spec.rdo);
        }
        if !cmds.is_empty() {
            nodes.push(OverlayNode::Path(Path2DItem {
                cmds,
                fill: Some(fill),
                fill_rule: FillRule::NonZero,
                stroke: None,
                dash_offset_pt: 0.0,
            }));
        }
    }
    let levels = spec.levels.max(1);
    let gamma = spec.gamma.max(0.05);
    let stroke_cmds = map_levels(1..levels, max_threads, |k| extract_contour_level(stri, k, levels, gamma, spec.rdo));
    if !stroke_cmds.is_empty() {
        nodes.push(OverlayNode::Path(Path2DItem {
            cmds: stroke_cmds,
            fill: None,
            fill_rule: FillRule::NonZero,
            stroke: Some(spec.stroke.clone()),
            dash_offset_pt: 0.0,
        }));
    }
    nodes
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
