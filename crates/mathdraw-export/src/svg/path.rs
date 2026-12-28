//! Compact SVG path data. Quantize the endpoints before taking differences.
use super::SvgViewport;
use glam::{DVec2, I64Vec2 as Point};
use mathdraw_core::{flatten_cmd_to_pdf_ops, PathCmd};
use std::fmt::Write;

pub(super) const MESH_GRID: i64 = mathdraw_core::ScreenTolerancePt::SVG_MESH_GRID_PER_PT;
pub(super) const PATH_GRID: i64 = mathdraw_core::ScreenTolerancePt::SVG_PATH_GRID_PER_PT;

impl SvgViewport {
    fn screen(self, p: DVec2) -> [f32; 2] {
        [self.ox + p.x as f32, self.page_h - (self.oy + p.y as f32)]
    }

    pub fn mesh(self, p: DVec2) -> Point {
        Point::from_array(self.screen(p).map(|x| (x * MESH_GRID as f32).round() as i64))
    }

    pub fn detail(self, p: DVec2) -> Point {
        Point::from_array(self.screen(p).map(|x| (f64::from(x) * PATH_GRID as f64).round_ties_even() as i64))
    }

    pub fn commands(self, cmds: &[PathCmd]) -> String {
        let mut path = Path::new(PATH_GRID);
        let point = |x, y| self.detail(DVec2::new(x, y));
        for cmd in flatten_cmd_to_pdf_ops(cmds) {
            match cmd {
                PathCmd::MoveTo { x, y } => path.start(point(x, y)),
                PathCmd::LineTo { x, y } => path.line(point(x, y)),
                PathCmd::CubicTo { x1, y1, x2, y2, x, y } => path.cubic(point(x1, y1), point(x2, y2), point(x, y)),
                PathCmd::Close => path.close(),
                PathCmd::QuadTo { .. } | PathCmd::ArcTo { .. } => unreachable!("converted to cubic segments"),
            }
        }
        path.data
    }
}

/// Pick the coarsest decimal grid representing every endpoint exactly.
/// SVG scales the local integers back to the page's point coordinates.
pub(super) fn grid_divisor(points: impl Iterator<Item = Point>, mut divisor: i64) -> i64 {
    for p in points {
        while p.x % divisor != 0 || p.y % divisor != 0 {
            divisor /= 10;
        }
        if divisor == 1 {
            break;
        }
    }
    divisor
}

pub(super) struct Path {
    pub data: String,
    scale: u64,
    current: Point,
    origin: Point,
    repeat: char,
}

impl Path {
    pub fn new(units_per_pt: i64) -> Self {
        Self { data: String::new(), scale: units_per_pt as u64, current: Point::ZERO, origin: Point::ZERO, repeat: ' ' }
    }

    pub fn reset(&mut self) {
        self.data.clear();
        self.current = Point::ZERO;
        self.origin = Point::ZERO;
        self.repeat = ' ';
    }

    fn number(&mut self, n: i64) {
        if n < 0 {
            self.data.push('-');
        } else if self.data.as_bytes().last().is_some_and(u8::is_ascii_digit) {
            self.data.push(' ');
        }
        let (v, unit) = (n.unsigned_abs(), self.scale);
        let mut rem = v % unit;
        if v >= unit || rem == 0 {
            let _ = write!(self.data, "{}", v / unit);
        }
        if rem != 0 {
            self.data.push('.');
        }
        while rem != 0 {
            rem *= 10;
            self.data.push((b'0' + (rem / unit) as u8) as char);
            rem %= unit;
        }
    }

    fn pair(&mut self, p: Point) {
        self.number(p.x);
        self.number(p.y);
    }

    fn command(&mut self, cmd: char) {
        if cmd != self.repeat {
            self.data.push(cmd);
        }
        self.repeat = cmd;
    }

    pub fn start(&mut self, p: Point) {
        // The first relative moveto is relative to the origin. Its extra
        // pairs, like those after any subsequent moveto, are lineto deltas.
        self.data.push('m');
        self.pair(p - self.current);
        self.repeat = 'l';
        self.origin = p;
        self.current = p;
    }

    pub fn line(&mut self, p: Point) {
        let v = p - self.current;
        if v.y == 0 {
            self.command('h');
            self.number(v.x);
        } else if v.x == 0 {
            self.command('v');
            self.number(v.y);
        } else {
            self.command('l');
            self.pair(v);
        }
        self.current = p;
    }

    pub fn cubic(&mut self, a: Point, b: Point, end: Point) {
        self.command('c');
        self.pair(a - self.current);
        self.pair(b - self.current);
        self.pair(end - self.current);
        self.current = end;
    }

    pub fn close(&mut self) {
        self.data.push('z');
        self.repeat = ' ';
        self.current = self.origin;
    }

    pub fn ring(&mut self, mut points: impl Iterator<Item = Point>) {
        if let Some(first) = points.next() {
            self.start(first);
            for p in points {
                self.line(p);
            }
            self.close();
        }
    }
}

/// A single path carries its own style. A repeated paint lives on its
/// enclosing group. The children keep their own coverage and alpha.
#[derive(Default)]
pub(super) struct Paths {
    style: String,
    first: Option<String>,
}

impl Paths {
    pub fn push(&mut self, out: &mut String, d: String, style: String) {
        if d.is_empty() {
            return;
        }
        if self.style != style {
            self.flush(out);
            // Unlike the pen and ink, vector-effect is not inherited.
            if style.contains("vector-effect=") {
                let _ = write!(out, r#"<path d="{d}" {style}/>"#);
            } else {
                self.style = style;
                self.first = Some(d);
            }
            return;
        }
        if let Some(first) = self.first.take() {
            let _ = write!(out, r#"<g {style}><path d="{first}"/>"#);
        }
        let _ = write!(out, r#"<path d="{d}"/>"#);
    }

    pub fn flush(&mut self, out: &mut String) {
        if let Some(d) = self.first.take() {
            let _ = write!(out, r#"<path d="{d}" {}/>"#, self.style);
        } else if !self.style.is_empty() {
            out.push_str("</g>");
        }
        self.style.clear();
    }
}
