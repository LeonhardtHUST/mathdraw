//! PDF Type 4 Free-Form Gouraud-Shaded Triangle Mesh encoder (ISO 32000-1 8.7.4.5.5).
//! Computes bounds, normalization, and quantization in `f64` against the exact
//! `/Decode` values that will be serialized into the PDF dictionary.
use glam::DVec2;
use mathdraw_core::clip_contour::GouraudMesh;
use mathdraw_core::scene::ProjectedTri2D;
use mathdraw_core::{ColorRgba, ScreenTolerancePt};

/// Coordinate quantization precision for PDF Type 4 shading streams.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CoordBits {
    Bits16 = 16,
    Bits24 = 24,
    Bits32 = 32,
}

impl CoordBits {
    pub const DEFAULT: Self = Self::Bits24;

    pub const fn bits(self) -> u8 {
        self as u8
    }

    pub const fn bytes_per_coord(self) -> usize {
        (self as usize) / 8
    }

    pub const fn max_quant(self) -> u64 {
        (1u64 << (self as u32)) - 1
    }
}

/// Encoded PDF Type 4 Free-Form Gouraud-Shaded Triangle Mesh payload.
pub(super) struct MeshShadingStream {
    pub(super) bits_per_coord: u8,
    pub(super) decode_f32: [f32; 4],
    pub(super) bytes: Vec<u8>,
}

/// Exact `f32` values written by `pdf-writer` (which formats `f32` via `ryu` / decimal).
/// Returns `(decode_min_f64, decode_max_f64, write_min_f32, write_max_f32)` such that
/// the written decimal text parses back to `decode_min_f64..=decode_max_f64` and encloses
/// `[min_v, max_v]`.
fn serializable_axis_bounds(min_v: f64, max_v: f64) -> (f64, f64, f32, f32) {
    let min_span = ScreenTolerancePt::PDF_SHADING_MIN_PT as f64;
    let hi_raw = if (max_v - min_v) < min_span { min_v + 1.0 } else { max_v };
    let span = hi_raw - min_v;

    // On ordinary spans, exact outward integers serialize verbatim with zero drift.
    let fl = min_v.floor();
    let ce = hi_raw.ceil();
    let exact_int_limit = 16_777_216.0_f64;
    if span >= 1.0 && fl.abs() <= exact_int_limit && ce.abs() <= exact_int_limit && (ce - fl) <= 2.0 * span {
        return (fl, ce, fl as f32, ce as f32);
    }

    // Otherwise snap outward to f32 and read back the exact decimal text pdf-writer emits.
    let mut lo_f = min_v as f32;
    while (lo_f as f64) > min_v {
        lo_f = lo_f.next_down();
    }
    let mut hi_f = hi_raw as f32;
    while (hi_f as f64) < hi_raw {
        hi_f = hi_f.next_up();
    }
    let lo_dec = pdf_f32_roundtrip(lo_f, min_v, false);
    let hi_dec = pdf_f32_roundtrip(hi_f, hi_raw, true);
    (lo_dec.0, hi_dec.0, lo_dec.1, hi_dec.1)
}

/// Formats `val` using `pdf-writer`'s f32 serialization and parses the decimal text back to f64,
/// stepping one f32 ULP outward if decimal formatting rounded inward past `target`.
fn pdf_f32_roundtrip(mut val: f32, target: f64, upward: bool) -> (f64, f32) {
    for _ in 0..4 {
        let parsed = format_pdf_f32(val).parse::<f64>().unwrap_or(val as f64);
        let ok = if upward { parsed >= target } else { parsed <= target };
        if ok {
            return (parsed, val);
        }
        val = if upward { val.next_up() } else { val.next_down() };
    }
    (val as f64, val)
}

fn format_pdf_f32(v: f32) -> String {
    let mut pdf = pdf_writer::Pdf::new();
    let mut arr = pdf.indirect(pdf_writer::Ref::new(1)).array();
    arr.item(v);
    drop(arr);
    let bytes = pdf.finish();
    let s = String::from_utf8_lossy(&bytes);
    if let (Some(a), Some(b)) = (s.find('['), s.find(']')) {
        return s[a + 1..b].trim().to_string();
    }
    format!("{v}")
}

fn bounds<'a>(tris: impl Iterator<Item = &'a ProjectedTri2D>) -> (DVec2, DVec2) {
    let inf = DVec2::splat(f64::INFINITY);
    tris.flat_map(|t| t.p).fold((inf, -inf), |(lo, hi), p| (lo.min(p), hi.max(p)))
}

fn quantize_coord_f64(val: f64, min_v: f64, max_v: f64, bits: CoordBits) -> u64 {
    let span = (max_v - min_v).max(ScreenTolerancePt::PDF_SHADING_MIN_PT as f64);
    let t = ((val - min_v) / span).clamp(0.0, 1.0);
    let max_q = bits.max_quant() as f64;
    (t * max_q).round().clamp(0.0, max_q) as u64
}

// Flag, two big endian coordinates and three colour components.
type Record = [u8; 12];

// The link opposite corner k is a possible strip continuation. Both
// endpoint records must match, including colour, at the chosen precision.
fn shared_edges(faces: &[[Record; 3]]) -> Vec<[Option<usize>; 3]> {
    let mut edges = std::collections::HashMap::<_, (usize, usize)>::new();
    let mut links = vec![[None; 3]; faces.len()];
    for (i, v) in faces.iter().enumerate() {
        for k in 0..3 {
            let (a, b) = (v[(k + 1) % 3], v[(k + 2) % 3]);
            if a == b {
                continue;
            }
            let key = (a.min(b), a.max(b));
            if let Some((j, o)) = edges.remove(&key) {
                links[i][k] = Some(j);
                links[j][o] = Some(i);
            } else {
                edges.insert(key, (i, k));
            }
        }
    }
    links
}

struct Encoder {
    data: MeshShadingStream,
    decode: [f64; 4],
    bits: CoordBits,
    tail: Option<[Record; 3]>,
}

impl Encoder {
    fn new(lo: DVec2, hi: DVec2, bits: CoordBits) -> Self {
        let (x0, x1, a, b) = serializable_axis_bounds(lo.x, hi.x);
        let (y0, y1, c, d) = serializable_axis_bounds(lo.y, hi.y);
        let data = MeshShadingStream { bits_per_coord: bits.bits(), decode_f32: [a, b, c, d], bytes: Vec::new() };
        Self { data, decode: [x0, x1, y0, y1], bits, tail: None }
    }

    fn vertex(&self, p: DVec2, c: ColorRgba) -> Record {
        let [x0, x1, y0, y1] = self.decode;
        let x = quantize_coord_f64(p.x, x0, x1, self.bits).to_be_bytes();
        let y = quantize_coord_f64(p.y, y0, y1, self.bits).to_be_bytes();
        let n = self.bits.bytes_per_coord();
        let mut r = [0; 12];
        r[1..=n].copy_from_slice(&x[8 - n..]);
        r[1 + n..=2 * n].copy_from_slice(&y[8 - n..]);
        let rgb = c.rgb8();
        r[1 + 2 * n..4 + 2 * n].copy_from_slice(&rgb);
        r
    }

    // Packed records go directly to Flate. A predictor row for every
    // vertex forces the reader to refill its input buffer one vertex at a time.
    fn write(&mut self, r: Record) {
        self.data.bytes.extend_from_slice(&r[..4 + 2 * self.bits.bytes_per_coord()]);
    }

    // ISO 32000 Type 4 flags 1 and 2 reuse BC or AC respectively.
    // Match the encoded colour as well as the position at both endpoints.
    fn triangle(&mut self, vertices: [Record; 3]) {
        if let Some([a, b, c]) = self.tail {
            for (flag, first) in [(1, b), (2, a)] {
                if first == c || !vertices.contains(&first) || !vertices.contains(&c) {
                    continue;
                }
                let Some(&last) = vertices.iter().find(|&&v| v != first && v != c) else { continue };
                let mut next = last;
                next[0] = flag;
                self.write(next);
                self.tail = Some([first, c, last]);
                return;
            }
        }
        for vertex in vertices {
            self.write(vertex);
        }
        self.tail = Some(vertices);
    }

    fn flat(&mut self, tris: &[ProjectedTri2D], offset: DVec2) {
        for (i, t) in tris.iter().enumerate() {
            let mut vertices = t.p.map(|p| self.vertex(p + offset, t.color));
            // A cyclic permutation preserves winding and leaves a shared
            // edge in the tail when starting a new strip.
            if let Some(next) = tris.get(i + 1) {
                if let Some(k) = t.p.iter().position(|p| !next.p.contains(p)) {
                    vertices.rotate_left(k);
                }
            }
            self.triangle(vertices);
        }
    }

    // Align only the outward displacement to the coordinate byte grid.
    // Real projected vertices always use all of the requested bits.
    fn support_width(&self, width: f64) -> DVec2 {
        let [x0, x1, y0, y1] = self.decode;
        let aligned = |span: f64| {
            let unit = span.max(f64::from(ScreenTolerancePt::PDF_SHADING_MIN_PT)) / self.bits.max_quant() as f64;
            let mut step = unit;
            while step * 256. <= width {
                step *= 256.;
            }
            (width / step).round().max(1.) * step
        };
        DVec2::new(aligned(x1 - x0), aligned(y1 - y0))
    }

    // Only non-overlapping faces of one continuous field may change
    // order. Prefer neighbours with fewer remaining exits, then source ID.
    fn mesh(&mut self, tris: &[ProjectedTri2D], origin: DVec2) {
        let faces: Vec<_> =
            tris.iter().map(|t| std::array::from_fn(|k| self.vertex(t.p[k] + origin, t.vertex_colors[k]))).collect();
        let links = shared_edges(&faces);
        let mut live = vec![true; faces.len()];
        for first in 0..faces.len() {
            let mut i = first;
            self.tail = None;
            while live[i] {
                live[i] = false;
                let degree = |j: usize| links[j].iter().flatten().filter(|&&n| live[n]).count();
                let mut v = faces[i];
                if self.tail.is_none() {
                    let best = links[i]
                        .iter()
                        .enumerate()
                        .filter_map(|(k, &j)| j.filter(|&j| live[j]).map(|j| (degree(j), j, k)))
                        .min();
                    v.rotate_left(best.map_or(0, |(_, _, k)| k));
                }
                self.triangle(v);
                let last = self.tail.unwrap()[2];
                let next = links[i]
                    .iter()
                    .flatten()
                    .copied()
                    .filter(|&j| live[j] && faces[j].contains(&last))
                    .min_by_key(|&j| (degree(j), j));
                let Some(j) = next else { break };
                i = j;
            }
        }
    }

    fn region(&mut self, mesh: &GouraudMesh, offset: DVec2) {
        for edge in &mesh.rim {
            for t in edge.strip(self.support_width(edge.width)) {
                self.triangle(std::array::from_fn(|k| self.vertex(t.p[k] + offset, t.vertex_colors[k])));
            }
        }
        // Real ink always covers support.
        self.mesh(&mesh.tris, offset);
    }
}

/// Keep a colour field in page coordinates. Every sh operator consumes
/// its whole stream, even for geometry outside the active clip.
pub(super) fn encode_gouraud_stream_bits(meshes: &[GouraudMesh], offset: DVec2, bits: CoordBits) -> MeshShadingStream {
    let (lo, hi) = bounds(meshes.iter().flat_map(|mesh| &mesh.tris));
    let pad = ScreenTolerancePt::GOURAUD_BLEED_PT.ceil();
    let mut enc = Encoder::new(lo + offset - pad, hi + offset + pad, bits);
    for mesh in meshes {
        enc.region(mesh, offset);
    }
    enc.data
}

/// A flat mesh keeps the same color at all three corners of each facet.
pub(super) fn encode_flat_stream_bits(tris: &[ProjectedTri2D], ox: f64, oy: f64, bits: CoordBits) -> MeshShadingStream {
    let (lo, hi) = bounds(tris.iter());
    let offset = DVec2::new(ox, oy);
    let mut enc = Encoder::new(lo + offset, hi + offset, bits);
    enc.flat(tris, offset);
    enc.data
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interleaved_faces_on_one_sheet_use_their_shared_edges() {
        let mut encoder = Encoder::new(DVec2::ZERO, DVec2::new(6., 1.), CoordBits::Bits24);
        let point = |i: usize| DVec2::new((i / 2) as f64, (i % 2) as f64);
        let tris: Vec<_> = [0, 2, 4, 6, 8, 1, 3, 5, 7, 9]
            .map(|i| {
                let p = [i, i + 1, i + 2].map(point);
                ProjectedTri2D::from_display(p, p.map(|q| ColorRgba::rgb(q.x as f32 / 6., q.y as f32, 0.)))
            })
            .into();
        encoder.mesh(&tris, DVec2::ZERO);
        // Three independent vertices to start and one for each neighbour.
        let bytes = encoder.data.bytes;
        assert_eq!(bytes.len(), (tris.len() + 2) * 10);
        let (records, _) = bytes.as_chunks::<10>();
        assert!(records[..3].iter().all(|record| record[0] == 0));
        assert!(records[3..].iter().all(|record| matches!(record[0], 1 | 2)));
    }
}
