use super::{
    fmt_rgb, mesh,
    path::{grid_divisor, Path, Paths, PATH_GRID},
    rgb, Rgb, SvgViewport,
};
use glam::{DVec2, I64Vec2 as Point};
use mathdraw_core::{
    text::{FontKey, TextAsset},
    FillRule, Ink, Paint, PaintGroup, Path2DItem, PathCmd, RenderError, StampContent, StampedAsset2D,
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

pub(super) struct Drawing<'a> {
    pub out: &'a mut String,
    pub vp: SvgViewport,
    pub bevel: f32,
    pub glyphs: &'a mut Glyphs,
    pub panel: usize,
    pub rasters: Vec<&'a mathdraw_core::ProjectedRaster2D>,
    pub next_raster: usize,
}

impl Drawing<'_> {
    pub fn paint(
        &mut self,
        prefix: &str,
        items: &[Paint],
        extra_clip: Option<&str>,
        precision: &super::precision::Precision,
    ) -> Result<(), RenderError> {
        let mut fills = mesh::Batch::new(self.vp, self.bevel, format!("m{prefix}"), precision);
        let mut tiles = Vec::new();
        let mut paths = Paths::default();
        for (i, p) in items.iter().enumerate().filter(|(_, p)| p.visible()) {
            if p.opacity < 1. || !matches!(p.ink, Ink::Surface(_) | Ink::Triangles(_)) {
                fills.flush(self.out)?;
            }
            if let Some(tile) = Tile::from_node(&p.ink, self.vp) {
                paths.flush(self.out);
                append_tile(&mut tiles, tile);
                continue;
            }
            flush_tiles(self.out, &mut tiles);
            if p.opacity < 1. || !matches!(p.ink, Ink::Path(_) | Ink::Curve(_) | Ink::Outline(_)) {
                paths.flush(self.out);
            }
            if p.opacity < 1. {
                let _ = write!(self.out, r#"<g opacity="{}">"#, p.opacity);
            }
            match &p.ink {
                Ink::Surface(sheet) => fills.push(self.out, sheet.triangles(), sheet.alpha(), self.bevel)?,
                Ink::Edges(sheet) => {
                    super::emit_svg_mesh_edges(self.out, sheet.mesh.material.mesh_edge.as_ref(), sheet.edges(), self.vp)
                }
                Ink::Triangles(tris) => {
                    for group in tris.chunk_by(|a, b| a.vertex_colors[0].a == b.vertex_colors[0].a) {
                        fills.push(self.out, group, group[0].vertex_colors[0].a, 0.)?;
                    }
                }
                Ink::Path(item) => self.path(item, &mut paths),
                Ink::Bands(bands) => {
                    for band in bands.iter() {
                        self.path(&band.path, &mut paths);
                    }
                }
                Ink::Outline(o) => super::emit_svg_chained_beziers(self.out, &mut paths, &o.paths, &o.stroke, self.vp),
                Ink::Curve(c) => super::emit_svg_curve(self.out, &mut paths, prefix, self.vp, i, c),
                Ink::Stamp(s) => emit_stamp(self.out, &format!("{prefix}_{i}"), s, extra_clip, self.vp, self.glyphs),
                Ink::Group(g) => self.group(&format!("{prefix}_{i}"), g, precision)?,
                Ink::Polys(ps) => super::emit_svg_wrapped_polys(self.out, ps, ps[0].front_facing, self.vp, self.bevel),
                Ink::Raster(_) => {
                    super::emit_svg_wrapped_rasters(self.out, self.panel, &self.rasters, self.next_raster, self.vp);
                    self.next_raster += 1;
                }
            }
            if p.opacity < 1. {
                fills.flush(self.out)?;
                paths.flush(self.out);
                self.out.push_str("</g>");
            }
        }
        fills.flush(self.out)?;
        flush_tiles(self.out, &mut tiles);
        paths.flush(self.out);
        Ok(())
    }

    fn path(&mut self, item: &Path2DItem, paths: &mut Paths) {
        let rect = item.rect().filter(|_| item.stroke.as_ref().is_some_and(|s| s.dash_pt.is_empty()));
        if let Some([x, y, w, h]) = rect {
            paths.flush(self.out);
            let x = x + f64::from(self.vp.ox);
            let y = f64::from(self.vp.page_h - self.vp.oy) - y - h;
            let attrs = path_attrs(item);
            let _ = writeln!(self.out, r#"<rect x="{x}" y="{y}" width="{w}" height="{h}" {attrs}/>"#);
        } else {
            paths.push(self.out, self.vp.commands(&item.cmds), path_attrs(item));
        }
    }

    fn group(
        &mut self,
        prefix: &str,
        group: &PaintGroup,
        precision: &super::precision::Precision,
    ) -> Result<(), RenderError> {
        let mut extra_clip = None;
        let parity = format!("ovr_{prefix}");
        if let Some(cmds) = &group.clip {
            let cid = format!("ovc_{prefix}");
            let cd = self.vp.commands(cmds);
            let rule = if group.rule == FillRule::EvenOdd { r#" clip-rule="evenodd""# } else { "" };
            let _ = writeln!(self.out, r#"<clipPath id="{cid}"><path d="{cd}"{rule}/></clipPath>"#);
            if group.rule != FillRule::EvenOdd && group.items.iter().any(is_raster) {
                let _ =
                    writeln!(self.out, r#"<clipPath id="{parity}"><path d="{cd}" clip-rule="evenodd"/></clipPath>"#);
                extra_clip = Some(parity.as_str());
            }
            let _ = writeln!(self.out, r#"<g clip-path="url(#{cid})">"#);
        }
        self.paint(prefix, &group.items, extra_clip, precision)?;
        if group.clip.is_some() {
            self.out.push_str("</g>\n");
        }
        Ok(())
    }
}

fn is_raster(p: &Paint) -> bool {
    matches!(&p.ink, Ink::Stamp(s) if matches!(s.content, StampContent::Raster(_)))
}

struct Tile {
    lo: Point,
    hi: Point,
    color: Rgb,
}

impl Tile {
    fn from_node(node: &Ink, vp: SvgViewport) -> Option<Self> {
        let Ink::Path(item) = node else { return None };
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
