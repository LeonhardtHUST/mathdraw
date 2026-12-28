use super::{
    fmt_rgb, mesh,
    path::{grid_divisor, Path, Paths, PATH_GRID},
    rgb, Rgb, SvgViewport,
};
use glam::{DVec2, I64Vec2 as Point};
use mathdraw_core::{
    text::{FontKey, TextAsset},
    FillRule, Overlay2DLayer, OverlayNode, Path2DItem, PathCmd, RenderError, StampContent, StampedAsset2D,
};
use std::collections::HashMap;
use std::fmt::Write;

#[derive(Default)]
pub(super) struct Glyphs {
    paths: HashMap<(FontKey, u16), Option<(usize, u16)>>,
}

impl Glyphs {
    fn paint(&mut self, out: &mut String, rect: [f64; 4], text: &TextAsset, vp: SvgViewport) {
        let Some(place) = text.placement(rect) else { return };
        let run = &text.run;
        let [sx, sy] = place.scale;
        let _ = write!(
            out,
            r#"<g fill="{}" fill-opacity="{}" transform="translate({} {}) scale(1 -1)">"#,
            fmt_rgb(text.color),
            text.color.a,
            vp.ox,
            vp.page_h - vp.oy
        );
        for item in &run.items {
            let index = self.paths.len();
            let id = self.paths.entry((run.font.key().clone(), item.gid)).or_insert_with(|| {
                let (cmds, units) = run.font.glyph_design_outline(item.gid).expect("validated glyph and snapshot");
                if cmds.is_empty() {
                    return None;
                }
                let d = mathdraw_core::path_cmds_to_svg_d(&cmds);
                let _ = write!(out, r#"<defs><path id="t{index}" d="{d}"/></defs>"#);
                Some((index, units))
            });
            let Some((id, units)) = *id else { continue };
            let [x, y] = place.point(item.origin);
            let scale = run.size_pt / f64::from(units);
            let [a, b, c, d] = item.transform.map(|v| v * scale);
            let _ = write!(
                out,
                r##"<use href="#t{id}" transform="matrix({} {} {} {} {x} {y})"/>"##,
                sx * a,
                sy * b,
                sx * c,
                sy * d
            );
        }
        out.push_str("</g>\n");
    }
}

pub(super) fn emit_layer(
    out: &mut String,
    prefix: &str,
    layer: &Overlay2DLayer,
    vp: SvgViewport,
    glyphs: &mut Glyphs,
) -> Result<(), RenderError> {
    if layer.clip_cmds.as_deref().is_some_and(|c| c.is_empty()) || layer.opacity <= 0.0 {
        return Ok(());
    }
    let has_opacity = layer.opacity < 1.0;
    if has_opacity {
        let _ = writeln!(out, "<g opacity=\"{:.4}\">", layer.opacity);
    }
    let parity = format!("ovr_{prefix}");
    let mut extra_clip = None;
    if let Some(cmds) = &layer.clip_cmds {
        let cid = format!("ovc_{prefix}");
        let cd = vp.commands(cmds);
        let rule = if layer.clip_rule == FillRule::EvenOdd { r#" clip-rule="evenodd""# } else { "" };
        let _ = writeln!(out, r#"<clipPath id="{cid}"><path d="{cd}"{rule}/></clipPath>"#);
        if layer.clip_rule != FillRule::EvenOdd && layer.nodes.iter().any(is_raster) {
            let _ = writeln!(out, r#"<clipPath id="{parity}"><path d="{cd}" clip-rule="evenodd"/></clipPath>"#);
            extra_clip = Some(parity.as_str());
        }
        let _ = writeln!(out, r#"<g clip-path="url(#{cid})">"#);
    }
    let mut fills = mesh::Batch::new(vp, 0., format!("o{prefix}"));
    let mut tiles = Vec::new();
    let mut paths = Paths::default();
    for (ni, node) in layer.nodes.iter().enumerate() {
        if !matches!(node, OverlayNode::TriBatch(_)) {
            fills.flush(out, false)?;
        }
        if let Some(tile) = Tile::from_node(node, vp) {
            paths.flush(out);
            append_tile(&mut tiles, tile);
            continue;
        }
        flush_tiles(out, &mut tiles);
        if !matches!(node, OverlayNode::Path(_)) {
            paths.flush(out);
        }
        match node {
            OverlayNode::Path(item) => paths.push(out, vp.commands(&item.cmds), path_attrs(item)),
            OverlayNode::Stamp(stamp) => emit_stamp(out, &format!("{prefix}_{ni}"), stamp, extra_clip, vp, glyphs),
            OverlayNode::TriBatch(tris) => {
                for group in tris.chunk_by(|a, b| a.vertex_colors[0].a == b.vertex_colors[0].a) {
                    fills.push(out, group, group[0].vertex_colors[0].a)?;
                }
            }
            OverlayNode::Group(child) => emit_layer(out, &format!("{prefix}_{ni}"), child, vp, glyphs)?,
        }
    }
    fills.flush(out, false)?;
    flush_tiles(out, &mut tiles);
    paths.flush(out);
    if layer.clip_cmds.is_some() {
        out.push_str("</g>\n");
    }
    if has_opacity {
        out.push_str("</g>\n");
    }
    Ok(())
}

fn is_raster(node: &OverlayNode) -> bool {
    matches!(node, OverlayNode::Stamp(s) if matches!(s.content, StampContent::Raster(_)))
}

struct Tile {
    lo: Point,
    hi: Point,
    color: Rgb,
}

impl Tile {
    fn from_node(node: &OverlayNode, vp: SvgViewport) -> Option<Self> {
        let OverlayNode::Path(item) = node else { return None };
        let fill = item.fill?;
        if item.stroke.is_some() || fill.a != 1. {
            return None;
        }
        use PathCmd::*;
        let [MoveTo { x, y }, LineTo { x: x1, y: y1 }, LineTo { x: x2, y: y2 }, LineTo { x: x3, y: y3 }, Close] =
            item.cmds[..]
        else {
            return None;
        };
        let [a, b, c, d] = [(x, y), (x1, y1), (x2, y2), (x3, y3)].map(|(x, y)| vp.detail(DVec2::new(x, y)));
        let (u, v) = (Point::new(a.x, c.y), Point::new(c.x, a.y));
        if a.x == c.x || a.y == c.y || !((b == u && d == v) || (b == v && d == u)) {
            return None;
        }
        Some(Self { lo: a.min(c), hi: a.max(c), color: fill.rgb8() })
    }

    fn extends(&self, other: &Self) -> bool {
        let (a, b) = (self, other);
        if self.color != other.color || a.lo.cmpgt(b.hi).any() || b.lo.cmpgt(a.hi).any() {
            return false;
        }
        (a.lo.x == b.lo.x && a.hi.x == b.hi.x) || (a.lo.y == b.lo.y && a.hi.y == b.hi.y)
    }
}

fn append_tile(tiles: &mut Vec<Tile>, tile: Tile) {
    if let Some(prev) = tiles.last_mut().filter(|t| t.extends(&tile)) {
        prev.lo = prev.lo.min(tile.lo);
        prev.hi = prev.hi.max(tile.hi);
    } else {
        tiles.push(tile);
    }
}

fn flush_tiles(out: &mut String, tiles: &mut Vec<Tile>) {
    if tiles.is_empty() {
        return;
    }
    let divisor = grid_divisor(tiles.iter().flat_map(|tile| [tile.lo, tile.hi]), PATH_GRID);
    let scale = PATH_GRID / divisor;
    if scale > 1 {
        let _ = write!(out, r#"<g transform="scale({})">"#, 1. / scale as f64);
    }
    let mut path = Path::new(1);
    for group in tiles.chunk_by(|a, b| a.color == b.color) {
        path.reset();
        for &Tile { lo, hi, .. } in group {
            let (lo, hi) = (lo / divisor, hi / divisor);
            path.ring([lo, Point::new(hi.x, lo.y), hi, Point::new(lo.x, hi.y)].into_iter());
        }
        let _ = write!(out, r#"<path d="{}" fill="{}"/>"#, path.data, rgb(group[0].color));
    }
    if scale > 1 {
        out.push_str("</g>");
    }
    tiles.clear();
}

fn path_attrs(item: &Path2DItem) -> String {
    let mut out = String::new();
    if let Some(c) = item.fill {
        let _ = write!(out, r#"fill="{}""#, fmt_rgb(c));
        if c.a != 1. || item.stroke.is_some() {
            let _ = write!(out, r#" fill-opacity="{:.3}""#, c.a);
        }
        if item.fill_rule == FillRule::EvenOdd {
            out.push_str(r#" fill-rule="evenodd""#);
        }
    } else {
        out.push_str(r#"fill="none""#);
    }
    if let Some(st) = &item.stroke {
        let _ = write!(out, " {}", super::pen_attrs(st));
        if !st.dash_pt.is_empty() && item.dash_offset_pt != 0. {
            let _ = write!(out, r#" stroke-dashoffset="{:.3}""#, st.dash_phase(f64::from(item.dash_offset_pt)));
        }
    }
    out
}

fn emit_stamp(
    out: &mut String,
    prefix: &str,
    stamp: &StampedAsset2D,
    raster_parity_clip: Option<&str>,
    vp: SvgViewport,
    glyphs: &mut Glyphs,
) {
    match &stamp.content {
        StampContent::Vector(shapes) => emit_shapes(out, stamp.rect, shapes, vp),
        StampContent::Text(text) => glyphs.paint(out, stamp.rect, text, vp),
        StampContent::Raster(r) => {
            let id = format!("overlay_{prefix}");
            super::define_image(out, r, &id);
            let [x, y, w, h] = stamp.rect;
            let tx = f64::from(vp.ox) + x;
            let ty = f64::from(vp.page_h - vp.oy) - y - h;
            if let Some(parity) = raster_parity_clip {
                let _ = writeln!(out, r##"<g clip-path="url(#{parity})">"##);
            }
            let _ = writeln!(out, r##"<use href="#{id}" transform="translate({tx} {ty}) scale({w} {h})"/>"##);
            if raster_parity_clip.is_some() {
                out.push_str("</g>\n");
            }
        }
    }
}

fn emit_shapes(out: &mut String, [x, y, w, h]: [f64; 4], shapes: &[mathdraw_core::VectorShape2D], vp: SvgViewport) {
    let mut paths = Paths::default();
    for shape in shapes.iter().filter(|s| s.exterior.len() >= 3) {
        let Some(fill) = shape.fill else { continue };
        let mut path = Path::new(PATH_GRID);
        for ring in std::iter::once(&shape.exterior).chain(&shape.holes) {
            path.ring(ring.iter().map(|p| vp.detail(DVec2::new(x + p[0] * w, y + p[1] * h))));
        }
        let style = format!(r#"fill="{}" fill-opacity="{:.3}" fill-rule="evenodd""#, fmt_rgb(fill), fill.a);
        paths.push(out, path.data, style);
    }
    paths.flush(out);
}
