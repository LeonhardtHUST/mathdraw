//! SVG fills use the original mean colour of each facet, even when only
//! one corner remains visible. Stroke and fill share the same path.
use super::path::{grid_divisor, Path, Paths, MESH_GRID};
use super::precision::Precision;
use super::{rgb, Rgb, SvgViewport};
use glam::I64Vec2 as Point;
use mathdraw_core::{scene::paint_ranks, ProjectedTri2D, RenderError};
use std::cmp::Reverse;
use std::collections::HashMap;
use std::fmt::Write;

#[derive(Clone, Copy)]
struct Facet {
    p: [Point; 3],
    color: Rgb,
    rank: usize,
    first: usize,
}

pub(super) fn area(a: Point, b: Point, c: Point) -> i128 {
    let (u, v) = (b - a, c - a);
    i128::from(u.x) * i128::from(v.y) - i128::from(u.y) * i128::from(v.x)
}

impl Facet {
    fn new(t: &ProjectedTri2D, vp: SvgViewport, precision: &Precision) -> Self {
        let p = t.p.map(|v| precision.position(vp.mesh(v)));
        let color = precision.rgb(t.color.rgb8());
        Self { p, color, rank: 0, first: 0 }
    }

    fn area(&self) -> i128 {
        area(self.p[0], self.p[1], self.p[2])
    }
}

// Use the projection's actual paint order. Within a disjoint set, the
// first occurrence of each ink fixes deterministic compound path order.
fn arrange(faces: &mut Vec<Facet>, vp: SvgViewport, opaque: bool) -> Result<(), RenderError> {
    let points = faces.iter().map(|f| f.p.map(|q| q.as_dvec2() / MESH_GRID as f64));
    let mut ranks = paint_ranks(points, opaque, vp.budget)?.into_iter().enumerate();
    let mut first = HashMap::new();
    faces.retain_mut(|face| {
        let (i, rank) = ranks.next().unwrap();
        let Some(rank) = rank else {
            return false;
        };
        face.rank = rank;
        face.first = *first.entry(face.color).or_insert(i);
        true
    });
    faces.sort_by_key(|face| (Reverse(face.rank), face.first));
    Ok(())
}

// Twin half-edges cancel exactly in the nonzero fill rule. Follow the next
// edge of the opposite face to keep holes and touching rings distinct.
fn next(e: usize) -> usize {
    if e % 3 == 2 {
        e - 2
    } else {
        e + 1
    }
}

fn twins(faces: &[Facet]) -> Vec<Option<usize>> {
    let mut open = HashMap::new();
    let mut paired = vec![None; faces.len() * 3];
    for (i, f) in faces.iter().enumerate() {
        for k in 0..3 {
            let (a, b) = (f.p[k], f.p[(k + 1) % 3]);
            let e = i * 3 + k;
            if let Some(other) = open.remove(&(b, a)) {
                paired[e] = Some(other);
                paired[other] = Some(e);
            } else {
                open.insert((a, b), e);
            }
        }
    }
    paired
}

fn uninterrupted(a: Point, b: Point, c: Point) -> bool {
    area(a, b, c) == 0 && b.cmpge(a.min(c)).all() && b.cmple(a.max(c)).all()
}

fn add_ring(path: &mut Path, ring: &[Point]) {
    let n = ring.len();
    let corners = (0..n).filter(|&i| !uninterrupted(ring[(i + n - 1) % n], ring[i], ring[(i + 1) % n]));
    path.ring(corners.map(|i| ring[i]));
}

fn boundary(path: &mut Path, faces: &[Facet]) {
    let paired = twins(faces);
    let mut seen = vec![false; paired.len()];
    let mut ring = Vec::new();
    for start in 0..paired.len() {
        if seen[start] || paired[start].is_some() {
            continue;
        }
        ring.clear();
        let mut e = start;
        while !seen[e] {
            seen[e] = true;
            ring.push(faces[e / 3].p[e % 3]);
            e = next(e);
            while let Some(twin) = paired[e] {
                e = next(twin);
            }
        }
        add_ring(path, &ring);
    }
}

fn write_facets(out: &mut String, faces: &[Facet], divisor: i64, bevel: f32, opaque: bool) {
    let paint = if bevel > 0. { "color" } else { "fill" };
    let mut paths = Paths::default();
    for group in faces.chunk_by(|a, b| a.color == b.color && (opaque || a.rank == b.rank)) {
        let mut path = Path::new(divisor);
        if group.len() == 1 {
            path.ring(group[0].p.into_iter());
        } else {
            boundary(&mut path, group);
        }
        paths.push(out, path.data, format!(r#"{paint}="{}""#, rgb(group[0].color)));
    }
    paths.flush(out);
}

fn write_stroke(out: &mut String, bevel: f32, units: i64) {
    if bevel > 0. {
        let width = (f64::from(bevel) * 1000.).round_ties_even() / 1000. * units as f64;
        let _ = write!(out, r#" stroke="currentColor" stroke-width="{width}" stroke-linejoin="bevel""#);
    }
}

fn paint(out: &mut String, faces: &[Facet], bevel: f32, alpha: f32, id: &str, step: i64) {
    let Some(first) = faces.first() else { return };
    let divisor = grid_divisor(faces.iter().flat_map(|f| f.p), MESH_GRID).max(step);
    let units = MESH_GRID / divisor;
    let opaque = alpha >= 1.;
    let backing = opaque && faces.iter().any(|f| f.color != first.color);
    if backing {
        // The same half-edge sum, independent of ink, is the nonzero
        // silhouette of the whole patch. Clip both passes as one image.
        let mut outline = Path::new(divisor);
        boundary(&mut outline, faces);
        let _ = write!(out, r#"<clipPath id="c{id}"><path d="{}"/></clipPath>"#, outline.data);
    }
    let _ = write!(out, r#"<g transform="scale({})""#, 1. / units as f64);
    if backing {
        let _ = write!(out, r#" clip-path="url(#c{id})" style="isolation:isolate""#);
    }
    if !opaque {
        let _ = write!(out, r#" fill-opacity="{alpha}""#);
    }
    if bevel > 0. {
        out.push_str(r#" fill="currentColor""#);
    }
    if backing {
        // The first pass supplies the colour at pixel centres. The second
        // samples the same paths with antialiasing, including their bevel.
        let _ = write!(out, r#"><g shape-rendering="crispEdges"><g id="{id}""#);
    } else {
        write_stroke(out, bevel, units);
    }
    out.push('>');
    write_facets(out, faces, divisor, bevel, opaque);
    if backing {
        let _ = write!(out, r##"</g></g><use href="#{id}""##);
        write_stroke(out, bevel, units);
        out.push_str("/>");
    }
    out.push_str("</g>\n");
}

/// A paint run ends at a change in compositing, clipping or bevel.
pub(super) struct Batch<'a> {
    precision: &'a Precision,
    faces: Vec<Facet>,
    vp: SvgViewport,
    bevel: f32,
    alpha: f32,
    prefix: String,
    number: usize,
}

impl<'a> Batch<'a> {
    pub fn new(vp: SvgViewport, bevel: f32, prefix: String, precision: &'a Precision) -> Self {
        Self { precision, faces: Vec::new(), vp, bevel, alpha: 1., prefix, number: 0 }
    }

    pub fn push(
        &mut self,
        out: &mut String,
        tris: &[ProjectedTri2D],
        alpha: f32,
        bevel: f32,
    ) -> Result<(), RenderError> {
        let bevel = if alpha < 1. { 0. } else { bevel };
        if self.alpha != alpha || self.bevel != bevel {
            self.flush(out)?;
        }
        self.bevel = bevel;
        self.alpha = alpha;
        for t in tris {
            let mut face = Facet::new(t, self.vp, self.precision);
            let area = face.area();
            if area == 0 {
                continue;
            }
            if area < 0 {
                face.p.swap(1, 2);
            }
            self.faces.push(face);
        }
        Ok(())
    }

    pub fn flush(&mut self, out: &mut String) -> Result<(), RenderError> {
        if self.faces.is_empty() {
            return Ok(());
        }
        if self.faces.len() > 1 {
            arrange(&mut self.faces, self.vp, self.alpha >= 1.)?;
        }
        let id = format!("{}_{}", self.prefix, self.number);
        self.number += 1;
        paint(out, &self.faces, self.bevel, self.alpha, &id, self.precision.step);
        self.faces.clear();
        Ok(())
    }
}
