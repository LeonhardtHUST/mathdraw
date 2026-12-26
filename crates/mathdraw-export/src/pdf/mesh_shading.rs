//! PDF Type 4 Free-Form Gouraud-Shaded Triangle Mesh encoder (ISO 32000-1 8.7.4.5.5).
//! Computes bounds, normalization, and quantization in `f64` against the exact
//! `/Decode` values that will be serialized into the PDF dictionary.
use glam::DVec2;
use mathdraw_core::clip_contour::{GouraudLayer, GouraudMesh};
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

fn bounds(tris: &[ProjectedTri2D]) -> (DVec2, DVec2) {
    let inf = DVec2::splat(f64::INFINITY);
    tris.iter().flat_map(|t| t.p).fold((inf, -inf), |(lo, hi), p| (lo.min(p), hi.max(p)))
}

fn quantize_coord_f64(val: f64, min_v: f64, max_v: f64, bits: CoordBits) -> u64 {
    let span = (max_v - min_v).max(ScreenTolerancePt::PDF_SHADING_MIN_PT as f64);
    let t = ((val - min_v) / span).clamp(0.0, 1.0);
    let max_q = bits.max_quant() as f64;
    (t * max_q).round().clamp(0.0, max_q) as u64
}

// Flag, two big endian coordinates and three colour components.
type Record = [u8; 12];

struct Encoder {
    data: MeshShadingStream,
    decode: [f64; 4],
    bits: CoordBits,
    tail: Option<[Record; 3]>,
    previous: Record,
}

impl Encoder {
    fn new(lo: DVec2, hi: DVec2, bits: CoordBits) -> Self {
        let (x0, x1, a, b) = serializable_axis_bounds(lo.x, hi.x);
        let (y0, y1, c, d) = serializable_axis_bounds(lo.y, hi.y);
        let data = MeshShadingStream { bits_per_coord: bits.bits(), decode_f32: [a, b, c, d], bytes: Vec::new() };
        Self { data, decode: [x0, x1, y0, y1], bits, tail: None, previous: [0; 12] }
    }

    fn vertex(&self, p: DVec2, c: ColorRgba) -> Record {
        let [x0, x1, y0, y1] = self.decode;
        let x = quantize_coord_f64(p.x, x0, x1, self.bits).to_be_bytes();
        let y = quantize_coord_f64(p.y, y0, y1, self.bits).to_be_bytes();
        let n = self.bits.bytes_per_coord();
        let mut r = [0; 12];
        r[1..=n].copy_from_slice(&x[8 - n..]);
        r[1 + n..=2 * n].copy_from_slice(&y[8 - n..]);
        let rgb = [c.r, c.g, c.b].map(|v| (v.clamp(0., 1.) * 255.).round() as u8);
        r[1 + 2 * n..4 + 2 * n].copy_from_slice(&rgb);
        r
    }

    // PNG Up is especially compact when only one coordinate byte changes.
    // Use the unfiltered record for an unrelated vertex.
    fn write(&mut self, r: Record) {
        let n = 4 + 2 * self.bits.bytes_per_coord();
        let changed = (1..n).filter(|&i| r[i] != self.previous[i]).count();
        let up = changed <= 3;
        self.data.bytes.push(if up { 2 } else { 0 });
        if up {
            self.data.bytes.extend((0..n).map(|i| r[i].wrapping_sub(self.previous[i])));
        } else {
            self.data.bytes.extend_from_slice(&r[..n]);
        }
        self.previous = r;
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

    fn run(&mut self, tris: &[ProjectedTri2D], offset: DVec2, colors: impl Fn(&ProjectedTri2D) -> [ColorRgba; 3]) {
        for (i, t) in tris.iter().enumerate() {
            let c = colors(t);
            let mut vertices = std::array::from_fn(|k| self.vertex(t.p[k] + offset, c[k]));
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

    fn region(&mut self, mesh: &GouraudMesh, offset: DVec2) {
        for edge in &mesh.rim {
            self.run(&edge.strip(self.support_width(edge.width)), offset, |t| t.vertex_colors);
        }
        // Real ink always covers support.
        self.run(&mesh.tris, offset, |t| t.vertex_colors);
    }
}

/// Pack disjoint colour regions side by side. A translation selects one
/// region in the shared resource without ever copying its interior data.
pub(super) fn encode_gouraud_stream_bits(
    layer: &GouraudLayer,
    offset: DVec2,
    bits: CoordBits,
) -> (MeshShadingStream, f32) {
    let inf = DVec2::splat(f64::INFINITY);
    let (lo, hi) =
        layer.regions.iter().map(|m| bounds(&m.tris)).fold((inf, -inf), |(lo, hi), (a, b)| (lo.min(a), hi.max(b)));
    let pad = ScreenTolerancePt::GOURAUD_BLEED_PT.ceil();
    let stride = (hi.x - lo.x).ceil() + 2. * pad;
    let shift = |k: usize| DVec2::X * (k as f64 * stride) + offset;
    let (lo, hi) = layer.regions.iter().enumerate().fold((inf, -inf), |(lo, hi), (i, m)| {
        let (a, b) = bounds(&m.tris);
        (lo.min(a + shift(i)), hi.max(b + shift(i)))
    });
    let mut enc = Encoder::new(lo - pad, hi + pad, bits);
    for (i, mesh) in layer.regions.iter().enumerate() {
        enc.region(mesh, shift(i));
    }
    (enc.data, stride as f32)
}

/// A flat mesh keeps the same color at all three corners of each facet.
pub(super) fn encode_flat_stream_bits(tris: &[ProjectedTri2D], ox: f64, oy: f64, bits: CoordBits) -> MeshShadingStream {
    let (lo, hi) = bounds(tris);
    let offset = DVec2::new(ox, oy);
    let mut enc = Encoder::new(lo + offset, hi + offset, bits);
    enc.run(tris, offset, |t| [t.color; 3]);
    enc.data
}
