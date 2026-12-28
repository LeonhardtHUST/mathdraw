mod mesh;
mod overlay;
mod path;

use mathdraw_core::RenderError;
use path::{Path, Paths, MESH_GRID, PATH_GRID};

use std::io::Cursor;

use base64::Engine;
use image::{ImageFormat, RgbaImage};
use mathdraw_core::ProjectedRaster2D;
use std::fmt::Write as FmtWrite;

use mathdraw_core::clip_contour::ClipContour2D;
use mathdraw_core::scene::{ProjectedMesh2D, ProjectedPoly2D, ProjectedTri2D};
use mathdraw_core::{ColorRgba, StrokeStyle, TransparencyMode};

use crate::ViewportPanel;

type Rgb = [u8; 3];

fn rgb([r, g, b]: Rgb) -> String {
    format!("#{r:02x}{g:02x}{b:02x}")
}

fn fmt_rgb(c: ColorRgba) -> String {
    rgb(c.rgb8())
}

fn width_attrs(width: f32) -> String {
    if width == 0. {
        r#"stroke-width="1px" vector-effect="non-scaling-stroke""#.into()
    } else {
        format!(r#"stroke-width="{width}""#)
    }
}

fn stroke_attrs(style: &StrokeStyle) -> String {
    format!("fill=\"none\" {}", pen_attrs(style))
}

fn pen_attrs(style: &StrokeStyle) -> String {
    format!(
        r#"stroke="{}" stroke-opacity="{}" {} {}"#,
        fmt_rgb(style.color),
        style.color.a,
        width_attrs(style.width_pt),
        style.svg_pen_attrs()
    )
}

#[derive(Clone, Copy)]
struct SvgViewport {
    ox: f32,
    oy: f32,
    page_h: f32,
    budget: usize,
}

fn emit_svg_clip_contours(out: &mut String, clip_id: &str, contours: &[ClipContour2D], vp: SvgViewport) -> bool {
    let mut path = Path::new(MESH_GRID);
    for contour in contours.iter().filter(|c| c.points.len() >= 3) {
        path.ring(contour.points.iter().map(|&p| vp.mesh(p)));
    }
    if path.data.is_empty() {
        return false;
    }
    let _ = writeln!(out, r#"<clipPath id="{clip_id}"><path d="{}" clip-rule="evenodd"/></clipPath>"#, path.data);
    true
}

fn emit_svg_mesh_edges(
    out: &mut String,
    mesh_edge: Option<&mathdraw_core::MeshEdge>,
    edges: &[mathdraw_core::scene::ProjectedEdge2D],
    vp: SvgViewport,
) {
    let Some(edge) = mesh_edge else { return };
    if edges.is_empty() {
        return;
    }
    let mut path = Path::new(MESH_GRID);
    for e in edges {
        path.start(vp.mesh(e.a));
        path.line(vp.mesh(e.b));
    }
    let _ = writeln!(out, r#"<path d="{}" {}/>"#, path.data, stroke_attrs(edge.style()));
}

fn ring_path(rings: &[Vec<glam::DVec2>], vp: SvgViewport) -> String {
    let mut path = Path::new(MESH_GRID);
    for ring in rings.iter().filter(|r| r.len() >= 3) {
        path.ring(ring.iter().map(|&p| vp.mesh(p)));
    }
    path.data
}

fn emit_svg_wrapped_polys(
    out: &mut String,
    polys: &[ProjectedPoly2D],
    front_only: bool,
    vp: SvgViewport,
    bevel_pt: f32,
) {
    let mut paths = Paths::default();
    for poly in polys.iter().filter(|p| p.front_facing == front_only && (!p.contours.is_empty() || !p.tris.is_empty()))
    {
        let fill = fmt_rgb(poly.color);
        if !poly.contours.is_empty() {
            let style = format!(r#"fill="{fill}" fill-opacity="{}" fill-rule="evenodd""#, poly.color.a);
            paths.push(out, ring_path(&poly.contours, vp), style);
            continue;
        }
        paths.flush(out);
        let grouped = poly.color.a < 1.0;
        if grouped {
            let _ = writeln!(out, "<g opacity=\"{}\">", poly.color.a);
        }
        let mut path = Path::new(MESH_GRID);
        for tri in &poly.tris {
            path.ring(tri.iter().map(|&p| vp.mesh(p)));
        }
        let d = path.data;
        if bevel_pt > 0.0 {
            let _ = writeln!(
                out,
                "<path d=\"{}\" fill=\"{}\" stroke=\"{}\" stroke-width=\"{:.3}\" stroke-linejoin=\"bevel\"/>",
                d, fill, fill, bevel_pt
            );
        } else {
            let _ = writeln!(out, "<path d=\"{}\" fill=\"{}\"/>", d, fill);
        }
        if grouped {
            let _ = writeln!(out, "</g>");
        }
    }
    paths.flush(out);
}

fn emit_svg_chained_beziers(
    out: &mut String,
    paths: &mut Paths,
    beziers: &mathdraw_core::silhouette::SilhouettePaths,
    style: &StrokeStyle,
    vp: SvgViewport,
) {
    if beziers.is_empty() {
        return;
    }
    let mut path = Path::new(PATH_GRID);
    for run in beziers.runs() {
        path.start(vp.detail(run[0].p0));
        for b in run {
            if b.is_line() {
                path.line(vp.detail(b.p3));
            } else {
                path.cubic(vp.detail(b.p1), vp.detail(b.p2), vp.detail(b.p3));
            }
        }
    }
    paths.push(out, path.data, stroke_attrs(style));
}

fn emit_svg_polyline(out: &mut String, paths: &mut Paths, points: &[glam::DVec2], attrs: String, vp: SvgViewport) {
    if points.len() < 2 {
        return;
    }
    let mut path = Path::new(PATH_GRID);
    path.start(vp.detail(points[0]));
    for &p in &points[1..] {
        path.line(vp.detail(p));
    }
    paths.push(out, path.data, attrs);
}

fn curve_attrs(style: &StrokeStyle, offset: f64) -> String {
    let mut attrs = stroke_attrs(style);
    if !style.dash_pt.is_empty() {
        let _ = write!(attrs, r#" stroke-dashoffset="{}""#, style.dash_phase(offset));
    }
    attrs
}

fn emit_svg_curve(
    out: &mut String,
    paths: &mut Paths,
    idx: usize,
    panel: &ViewportPanel<'_>,
    vp: SvgViewport,
    ci: usize,
) {
    let curve = &panel.scene.curves[ci];
    let style = &curve.visible_stroke;
    let clipped = !curve.visible_clip.is_empty();
    if clipped {
        paths.flush(out);
        let id = format!("curve_{idx}_{ci}");
        emit_svg_clip_contours(out, &id, &curve.visible_clip, vp);
        let _ = writeln!(out, r#"<g clip-path="url(#{id})">"#);
    }
    for seg in curve.segments.iter().filter(|s| s.visible) {
        if let Some(cols) = &seg.colors {
            crate::colored::spans(seg, cols, style, |points, pen, offset| {
                emit_svg_polyline(out, paths, points, curve_attrs(pen, offset), vp);
            });
        } else {
            emit_svg_polyline(out, paths, &seg.points, curve_attrs(style, seg.dash_offset_pt), vp);
        }
    }
    if clipped {
        paths.flush(out);
        let _ = writeln!(out, "</g>");
    }
}

fn raster_source(rasters: &[ProjectedRaster2D], index: usize) -> usize {
    let wr = &rasters[index];
    rasters[..index]
        .iter()
        .position(|r| {
            r.interpolate == wr.interpolate
                && std::sync::Arc::ptr_eq(&r.rgb, &wr.rgb)
                && std::sync::Arc::ptr_eq(&r.alpha, &wr.alpha)
        })
        .unwrap_or(index)
}

fn define_raster(out: &mut String, panel_idx: usize, rasters: &[ProjectedRaster2D], index: usize) {
    let wr = &rasters[index];
    let first = raster_source(rasters, index);
    let id = format!("img_{panel_idx}_{first}");
    if first == index {
        define_image(out, wr, &id);
    }
}

fn define_image(out: &mut String, wr: &ProjectedRaster2D, id: &str) {
    let rgba =
        wr.rgb.as_chunks::<3>().0.iter().zip(wr.alpha.iter()).flat_map(|(c, &a)| [c[0], c[1], c[2], a]).collect();
    let Some(img) = RgbaImage::from_raw(wr.width, wr.height, rgba) else {
        return;
    };
    let mut bytes = Vec::new();
    if img.write_to(&mut Cursor::new(&mut bytes), ImageFormat::Png).is_err() {
        return;
    }
    let b64 = base64::engine::general_purpose::STANDARD.encode(&bytes);
    let mode = if wr.interpolate { "auto" } else { "pixelated" };
    let _ = writeln!(
        out,
        r#"<defs><image id="{id}" image-rendering="{mode}" width="1" height="1" preserveAspectRatio="none" href="data:image/png;base64,{b64}"/></defs>"#
    );
}

fn emit_svg_wrapped_rasters(
    out: &mut String,
    panel_idx: usize,
    rasters: &[ProjectedRaster2D],
    index: usize,
    vp: SvgViewport,
) {
    let SvgViewport { ox, oy, page_h, .. } = vp;
    let wr = &rasters[index];
    if wr.clip_rings.is_empty() || wr.width == 0 || wr.height == 0 {
        return;
    }
    let first = raster_source(rasters, index);
    let cid = format!("rc_{panel_idx}_{index}");
    let id = format!("img_{panel_idx}_{first}");
    let d = ring_path(&wr.clip_rings, vp);
    let x = ox + wr.bbox_min.x as f32;
    let w = (wr.bbox_max.x - wr.bbox_min.x) as f32;
    let h = (wr.bbox_max.y - wr.bbox_min.y) as f32;
    let y = page_h - (oy + wr.bbox_max.y as f32);
    let _ = writeln!(
        out,
        r##"<clipPath id="{cid}"><path d="{d}" clip-rule="evenodd"/></clipPath><g clip-path="url(#{cid})"><use href="#{id}" transform="translate({x} {y}) scale({w} {h})"/></g>"##
    );
}

fn panel_border(out: &mut String, panel: &ViewportPanel<'_>, page_h_pt: f32) {
    let (ox, oy) = (panel.offset_x_pt, panel.offset_y_pt);
    let vp_w = panel.scene.viewport_pt.0 as f32;
    let vp_h = panel.scene.viewport_pt.1 as f32;
    let y_top = page_h_pt - (oy + vp_h);

    let border_w = panel.scene.tuning.panel_border_width_pt;
    if border_w > 0.0 {
        let _ = writeln!(
            out,
            "<rect x=\"{:.4}\" y=\"{:.4}\" width=\"{:.4}\" height=\"{:.4}\" fill=\"none\" stroke=\"#d6dbe3\" stroke-width=\"{:.3}\"/>",
            ox, y_top, vp_w, vp_h, border_w
        );
    }
}
fn paint_layers(
    out: &mut String,
    idx: usize,
    panel: &ViewportPanel<'_>,
    vp: SvgViewport,
    layers: &[mathdraw_core::Paint],
) {
    use mathdraw_core::Ink;
    let scene = panel.scene;
    let mut paths = Paths::default();
    for layer in layers {
        if layer.opacity < 1. || !matches!(layer.ink, Ink::Curve(_) | Ink::Outline(_)) {
            paths.flush(out);
        }
        if layer.opacity < 1. {
            let _ = writeln!(out, r#"<g opacity="{}">"#, layer.opacity);
        }
        match &layer.ink {
            Ink::Polys(r) => {
                let ps = &scene.wrapped_polys[r.clone()];
                emit_svg_wrapped_polys(out, ps, ps[0].front_facing, vp, scene.tuning.anti_seam_bevel_pt);
            }
            Ink::Raster(i) => emit_svg_wrapped_rasters(out, idx, &scene.wrapped_rasters, *i, vp),
            Ink::Group(children) => paint_layers(out, idx, panel, vp, children),
            Ink::Outline(i) => {
                let outline = &scene.outlines[*i];
                emit_svg_chained_beziers(out, &mut paths, &outline.paths, &outline.stroke, vp);
            }
            Ink::Curve(i) => emit_svg_curve(out, &mut paths, idx, panel, vp, *i),
        }
        if layer.opacity < 1. {
            paths.flush(out);
            out.push_str("</g>");
        }
    }
    paths.flush(out);
}

fn panel_background(out: &mut String, idx: usize, panel: &ViewportPanel<'_>, page_h_pt: f32) {
    let ox = panel.offset_x_pt;
    let oy = panel.offset_y_pt;
    if let Some(bg) = panel.scene.background {
        let (w, h) = panel.scene.viewport_pt;
        let _ = writeln!(
            out,
            r#"<rect x="{ox}" y="{}" width="{w}" height="{h}" fill="{}" fill-opacity="{}"/>"#,
            page_h_pt - oy - h as f32,
            fmt_rgb(bg),
            bg.a
        );
    }
    panel_border(out, panel, page_h_pt);
    for i in 0..panel.scene.wrapped_rasters.len() {
        define_raster(out, idx, &panel.scene.wrapped_rasters, i);
    }
}

struct Sheet<'a> {
    faces: &'a [ProjectedTri2D],
    clips: &'a [ClipContour2D],
    edges: &'a [mathdraw_core::scene::ProjectedEdge2D],
}

impl<'a> Sheet<'a> {
    fn sides(mesh: &'a ProjectedMesh2D) -> [Self; 2] {
        [
            Self { faces: &mesh.back_tris, clips: &mesh.back_clip_contours, edges: &mesh.back_mesh_edges },
            Self { faces: &mesh.front_tris, clips: &mesh.front_clip_contours, edges: &mesh.front_mesh_edges },
        ]
    }
}

struct Panel<'b> {
    out: &'b mut String,
    vp: SvgViewport,
    fills: mesh::Batch,
}

impl Panel<'_> {
    fn flush(&mut self) -> Result<(), RenderError> {
        self.fills.flush(self.out, false)
    }

    fn side(&mut self, side: Sheet<'_>, mesh: &ProjectedMesh2D, id: &str) -> Result<(), RenderError> {
        let material = &mesh.material;
        let alpha = material.base_color.a;
        let grouped = material.transparency == TransparencyMode::PerSheetGroup && alpha < 1.;
        let strokes = material.mesh_edge.as_ref();
        let has_edges = strokes.is_some() && !side.edges.is_empty();
        if side.faces.is_empty() && !has_edges {
            return Ok(());
        }
        let mut clip = false;
        if grouped {
            self.flush()?;
            clip = emit_svg_clip_contours(self.out, id, side.clips, self.vp);
            let _ = write!(self.out, r#"<g opacity="{alpha}""#);
            if clip {
                let _ = write!(self.out, r#" clip-path="url(#{id})""#);
            }
            self.out.push('>');
        }
        let a = if material.transparency == TransparencyMode::PerFacet { alpha } else { 1. };
        self.fills.push(self.out, side.faces, a)?;
        if grouped || has_edges {
            self.fills.flush(self.out, clip)?;
        }
        emit_svg_mesh_edges(self.out, strokes, side.edges, self.vp);
        if grouped {
            self.out.push_str("</g>\n");
        }
        Ok(())
    }

    fn paint(&mut self, idx: usize, panel: &ViewportPanel<'_>, slot: usize) -> Result<(), RenderError> {
        let layers = panel.scene.paint_at(slot);
        if !layers.is_empty() {
            self.flush()?;
            paint_layers(self.out, idx, panel, self.vp, layers);
        }
        Ok(())
    }
}

fn emit_svg_panel(
    out: &mut String,
    idx: usize,
    panel: &ViewportPanel<'_>,
    page_h: f32,
    glyphs: &mut overlay::Glyphs,
) -> Result<(), RenderError> {
    panel_background(out, idx, panel, page_h);
    let scene = panel.scene;
    let bevel = scene.tuning.anti_seam_bevel_pt.max(0.);
    let vp = SvgViewport {
        ox: panel.offset_x_pt,
        oy: panel.offset_y_pt,
        page_h,
        budget: scene.tuning.max_visibility_memory_bytes,
    };
    let _ = writeln!(out, r#"<g clip-path="url(#vp_{idx})">"#);
    let mut drawing = Panel { out, vp, fills: mesh::Batch::new(vp, bevel, format!("m{idx}")) };
    for (mi, mesh) in scene.meshes.iter().enumerate() {
        let [back, front] = Sheet::sides(mesh);
        let whole = mesh.material.transparency == TransparencyMode::WholeObjectGroup && mesh.material.base_color.a < 1.;
        drawing.paint(idx, panel, 2 * mi)?;
        if whole {
            drawing.paint(idx, panel, 2 * mi + 1)?;
            drawing.flush()?;
            let _ = writeln!(drawing.out, r#"<g opacity="{}">"#, mesh.material.base_color.a);
        }
        drawing.side(back, mesh, &format!("mc_{idx}_{mi}_b"))?;
        if !whole {
            drawing.paint(idx, panel, 2 * mi + 1)?;
        }
        drawing.side(front, mesh, &format!("mc_{idx}_{mi}_f"))?;
        if whole {
            drawing.flush()?;
            drawing.out.push_str("</g>\n");
        }
    }
    drawing.flush()?;
    drawing.paint(idx, panel, scene.meshes.len() * 2)?;
    emit_svg_wrapped_polys(out, &scene.labels, true, vp, bevel);
    for (li, layer) in scene.overlays_2d.iter().enumerate() {
        overlay::emit_layer(out, &format!("{idx}_{li}"), layer, vp, glyphs)?;
    }
    out.push_str("</g>\n");
    Ok(())
}

// Non-scaling strokes resist SVG transforms, but browser page zoom also
// magnifies CSS pixels. Select the nearest device-pixel width on screen.
// Eight steps per octave bound the width error to about 4.5% (1..16 dppx).
fn emit_hairline_css(out: &mut String) {
    if !out.contains(r#"vector-effect="non-scaling-stroke""#) {
        return;
    }
    out.push_str("<style>\n");
    for step in 1..=32 {
        let density = 2_f64.powf(f64::from(step) / 8.);
        let threshold = density / 2_f64.powf(1. / 16.);
        let width = density.recip();
        let _ = writeln!(
            out,
            r#"@media screen and (min-resolution:{threshold:.4}dppx) {{[vector-effect="non-scaling-stroke"] {{stroke-width:{width:.5}px}}}}"#
        );
    }
    out.push_str("</style>\n");
}

/// Exports physical-pt viewport panels as SVG, with text converted to paths.
pub fn write_vector_svg(page_w_pt: f32, page_h_pt: f32, panels: &[ViewportPanel<'_>]) -> Result<String, RenderError> {
    let mut out = String::with_capacity(16384);
    let _ = writeln!(
        out,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{:.4}pt\" height=\"{:.4}pt\" viewBox=\"0 0 {:.4} {:.4}\">",
        page_w_pt, page_h_pt, page_w_pt, page_h_pt
    );
    let _ = writeln!(
        out,
        "<rect x=\"0\" y=\"0\" width=\"{:.4}\" height=\"{:.4}\" fill=\"#ffffff\"/>",
        page_w_pt, page_h_pt
    );
    let _ = writeln!(out, "<defs>");
    let reuse = crate::repeated_panels(panels);
    let mut glyphs = overlay::Glyphs::default();
    for (idx, panel) in panels.iter().enumerate() {
        if reuse[idx].is_some_and(|id| id != idx) {
            continue;
        }
        let vp_w = panel.scene.viewport_pt.0 as f32;
        let vp_h = panel.scene.viewport_pt.1 as f32;
        let y_top = page_h_pt - (panel.offset_y_pt + vp_h);
        let _ = writeln!(
            out,
            "<clipPath id=\"vp_{}\"><rect x=\"{:.4}\" y=\"{:.4}\" width=\"{:.4}\" height=\"{:.4}\"/></clipPath>",
            idx, panel.offset_x_pt, y_top, vp_w, vp_h
        );
    }
    let _ = writeln!(out, "</defs>");
    for (idx, panel) in panels.iter().enumerate() {
        match reuse[idx] {
            Some(id) if id != idx => {
                let dx = panel.offset_x_pt - panels[id].offset_x_pt;
                let dy = panels[id].offset_y_pt - panel.offset_y_pt;
                let _ = writeln!(out, r##"<use href="#panel_{id}" x="{dx}" y="{dy}"/>"##);
            }
            Some(_) => {
                let _ = writeln!(out, r#"<g id="panel_{idx}">"#);
                emit_svg_panel(&mut out, idx, panel, page_h_pt, &mut glyphs)?;
                out.push_str("</g>\n");
            }
            None => emit_svg_panel(&mut out, idx, panel, page_h_pt, &mut glyphs)?,
        }
    }
    emit_hairline_css(&mut out);
    let _ = writeln!(out, "</svg>");
    Ok(out)
}
