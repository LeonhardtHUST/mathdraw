//! Map every supplied row into native page-space paths. This is not a solver.
use super::axes::{plot, Axes};
use super::nodal::NodalDrawing;
use super::spec::{data_err, unit_position, Figure, Format, Kind, MAX_OUTPUT};
use super::{err, Result};
use mathdraw_core::text::{shape_text, TextSpec};
use mathdraw_core::{
    ColorRgba, FillRule, Overlay2DLayer, OverlayNode, Path2DItem, PathCmd, RenderedScene2D, StampedAsset2D, StrokeStyle,
};
use mathdraw_export::{write_vector_pdf, write_vector_svg, PdfTextMode, ViewportPanel};
use std::sync::Arc;

pub(super) const INK: ColorRgba = ColorRgba::rgb(0.10, 0.19, 0.29);
const LINE: ColorRgba = ColorRgba::rgb(0.04, 0.37, 0.59);
const PAGE_PAD: f64 = 8.0;

pub(super) fn path(cmds: Vec<PathCmd>, fill: Option<ColorRgba>, pen: Option<StrokeStyle>) -> OverlayNode {
    OverlayNode::Path(Path2DItem { cmds, fill_rule: FillRule::NonZero, fill, stroke: pen, dash_offset_pt: 0.0 })
}
pub(super) fn start([x, y]: [f64; 2]) -> PathCmd {
    PathCmd::MoveTo { x, y }
}
pub(super) fn line([x, y]: [f64; 2]) -> PathCmd {
    PathCmd::LineTo { x, y }
}

pub(super) fn cell_color(t: f64) -> ColorRgba {
    let t = t as f32;
    ColorRgba::rgb(0.10 + 0.75 * t, 0.20 + 0.72 * t, 0.40 + 0.28 * t)
}

pub(super) fn number(x: f64) -> String {
    if x != 0.0 && !(0.0001..1000000.0).contains(&x.abs()) {
        format!("{x:e}")
    } else {
        x.to_string()
    }
}

pub(super) fn label(text: &str, x: f64, y: f64, max_width: f64, align: [f64; 2]) -> Result<OverlayNode> {
    let spec = TextSpec { font: Default::default(), shaping: Default::default(), size_pt: 9.0 };
    let run = Arc::new(shape_text(&spec, text).map_err(|e| data_err("LABEL", e))?);
    let [l, b, r, t] = run.metrics.ink.ok_or_else(|| data_err("LABEL", "label has no ink"))?;
    let scale = (max_width / (r - l)).min(1.0);
    let (width, height) = ((r - l) * scale, (t - b) * scale);
    let rect = [x - align[0] * width, y - align[1] * height, width, height];
    Ok(OverlayNode::Stamp(StampedAsset2D::from_asset(&run.asset(INK), rect, None)))
}

pub(super) fn caption(axis: &str, [lo, hi]: [f64; 2], unit: &str) -> String {
    format!("{axis}: [{} .. {}] {unit}", number(lo), number(hi))
}

fn legend(nodes: &mut Vec<OverlayNode>, f: &Figure) -> Result<()> {
    let (Some(range), Some(unit)) = (f.value_range, f.value_unit.as_deref()) else { return Ok(()) };
    let [w, h] = f.size_pt;
    let y = h - 13.;
    let key_width = (w * 0.19).min(65.0);
    for i in 0..32 {
        let left = PAGE_PAD + key_width * f64::from(i) / 32.0;
        let right = PAGE_PAD + key_width * f64::from(i + 1) / 32.0;
        let cmds =
            vec![start([left, y]), line([right, y]), line([right, y + 5.]), line([left, y + 5.]), PathCmd::Close];
        nodes.push(path(cmds, Some(cell_color(f64::from(i) / 31.0)), None));
    }
    let x = PAGE_PAD + key_width + 5.;
    nodes.push(label(&caption("cell", range, unit), x, y - 1.0, w - PAGE_PAD - x, [0., 0.])?);
    Ok(())
}

pub(super) fn point(x: f64, y: f64, f: &Figure) -> Result<[f64; 2]> {
    let u = unit_position(x, f.x_range)?;
    let v = unit_position(y, f.y_range)?;
    let [l, r, b, t] = plot(f)?;
    Ok([l + u * (r - l), b + v * (t - b)])
}

#[derive(Default)]
pub(super) struct Drawing {
    lines: Vec<PathCmd>,
    cells: Vec<OverlayNode>,
    nodal: NodalDrawing,
}

impl Drawing {
    pub(super) fn add(&mut self, row: &[u8], f: &Figure) -> Result<()> {
        if f.kind == Kind::Triangles2dVertexScalar {
            return self.nodal.add(row, f);
        }
        let mut d = [0.0; 7];
        let (scalars, remainder) = row.as_chunks::<8>();
        debug_assert!(remainder.is_empty(), "validated row");
        for (slot, eight) in d.iter_mut().zip(scalars) {
            *slot = f64::from_le_bytes(*eight);
        }
        let a = point(d[0], d[1], f)?;
        if f.kind == Kind::Polyline2d {
            self.lines.push(if self.lines.is_empty() { start(a) } else { line(a) });
            return Ok(());
        }
        let b = point(d[2], d[3], f)?;
        if f.kind == Kind::Segments2d {
            self.lines.extend([start(a), line(b)]);
            return Ok(());
        }
        let c = point(d[4], d[5], f)?;
        let t = unit_position(d[6], f.value_range.expect("checked figure"))?;
        let area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        if area == 0.0 {
            return err("DEGENERATE", "triangle has zero projected area");
        }
        let (b, c) = if area > 0.0 { (b, c) } else { (c, b) };
        self.cells.push(path(vec![start(a), line(b), line(c), PathCmd::Close], Some(cell_color(t)), None));
        Ok(())
    }

    pub(super) fn export(self, f: &Figure) -> Result<Vec<u8>> {
        let [w, h] = f.size_pt;
        let (mut nodes, chrome) = Axes::new(f)?.take();
        if !self.lines.is_empty() {
            nodes.push(path(self.lines, None, Some(StrokeStyle::solid(LINE, 1.0))));
        }
        nodes.extend(self.cells);
        nodes.extend(self.nodal.nodes());
        nodes.extend(chrome);
        if f.kind == Kind::Triangles2dVertexScalar {
            super::nodal::legend(&mut nodes, f)?;
        } else {
            legend(&mut nodes, f)?;
        }
        let mut scene = RenderedScene2D::empty((w, h));
        scene.push_overlay(Overlay2DLayer::from_nodes(nodes));
        let panels = [ViewportPanel { offset_x_pt: 0., offset_y_pt: 0., scene: &scene }];
        let bytes = match f.format {
            Format::Svg => write_vector_svg(w as f32, h as f32, &panels, Default::default())
                .map(String::into_bytes)
                .map_err(|e| data_err("EXPORT", e))?,
            Format::Pdf => write_vector_pdf(w as f32, h as f32, &panels, PdfTextMode::PdfRequireEmbedded)
                .map(|(b, _)| b)
                .map_err(|e| data_err("EXPORT", e))?,
        };
        if bytes.len() > MAX_OUTPUT {
            return err("OUTPUT_BUDGET", "artifact exceeds byte limit");
        }
        Ok(bytes)
    }
}
