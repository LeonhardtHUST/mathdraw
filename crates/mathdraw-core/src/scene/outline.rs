//! Fit outlines after surface ordering. A mesh can have several paint batches
//! or no surviving fill at all. Neither is a depth test for its line work.
use super::*;
use crate::silhouette::{crease_outlines, smooth_outlines, Occlusion, OutlineView, Outlines};
use crate::visibility::StrokeLayer;
use crate::VisibilityContext;

fn paths(mesh: &SceneMesh, view: &OutlineView<'_>) -> Outlines {
    let smooth =
        mesh.material.shading == ShadingMode::Gouraud && !crate::geometry::rotation::straight_generators(&mesh.mesh);
    let mut result = if smooth { smooth_outlines(&mesh.mesh, view) } else { Outlines::new() };
    for (layer, lines) in crease_outlines(&mesh.mesh, view, mesh.material.crease_angle_deg, !smooth) {
        result.entry(layer).or_default().append(lines);
    }
    result
}

pub(super) fn render(
    panel: &mut Projection,
    rims: &stroke::Rims<'_>,
    sources: &[Source],
    ctx: &VisibilityContext,
    cover: &order::Cover,
    policy: LineVisibility,
) {
    let (meshes, raw) = (rims.meshes, rims.raw);
    let requested = |m: &&SceneMesh| m.silhouette_stroke.is_some() || m.hidden_silhouette_stroke.is_some();
    if !raw.iter().any(requested) {
        return;
    }
    let vp = panel.viewport_pt;
    let indexes: Vec<_> =
        raw.iter().map(|m| VisibilityContext::build(&[&m.mesh], ctx.camera, vp, ctx.tuning)).collect();
    let mut visible = vec![cover.end; raw.len()];
    let glass = 2 * meshes.partition_point(|m| m.material.base_color.a >= 1.);
    for (i, m) in meshes.iter().enumerate() {
        visible[m.source_mesh] = if m.material.base_color.a >= 1. { glass } else { 2 * (i + 1) };
    }
    let mut foreground = Vec::new();
    for (i, m) in raw.iter().enumerate().filter(|(_, m)| requested(m)) {
        let blockers: Vec<_> = indexes
            .iter()
            .enumerate()
            .filter(|(j, _)| *j == i || Opacity::of(raw[*j].material.base_color.a).blocks(policy))
            .map(|(j, index)| (index, i == j))
            .collect();
        let layer = |state, mid| {
            if state == Occlusion::Visible {
                return m.silhouette_stroke.as_ref().map(|_| StrokeLayer::Visible(visible[i]));
            }
            let pen = m.hidden_silhouette_stroke.as_ref()?;
            let support = (state == Occlusion::External).then_some(i);
            stroke::hidden_layer(pen, cover, || stroke::through_glass(mid, ctx, cover, support))
        };
        let view =
            OutlineView { bvhs: &blockers, camera: &ctx.camera, viewport_pt: vp, tuning: &ctx.tuning, layer: &layer };
        for (key, paths) in paths(m, &view) {
            let stroke = match key {
                StrokeLayer::Hidden(_) => m.hidden_silhouette_stroke.as_ref().unwrap().style(),
                StrokeLayer::Visible(_) => m.silhouette_stroke.as_ref().unwrap(),
            };
            let mut source = sources[i].clone();
            if source.role == PaintRole::Surface {
                source.role = PaintRole::Outline;
            }
            source.pen = Pen::stroke(key.hidden(), m.hidden_silhouette_stroke.as_ref());
            let limits = paths
                .runs()
                .zip(&paths.spans)
                .map(|(run, span)| {
                    let endpoints = [(run[0].p0, span.start), (run.last().unwrap().p3, span.end)];
                    let points = endpoints.into_iter().filter_map(|(p, e)| (e == Endpoint::Occluded).then_some(p));
                    rims.at(points, Some(i), policy == LineVisibility::HiddenLine)
                })
                .collect();
            let ink = Ink::Outline(ProjectedOutline2D { paths, limits, stroke: stroke.clone() }.into());
            let dest = if key.hidden() { &mut panel.placed } else { &mut foreground };
            dest.push((key.before(), Paint::new(source, ink)));
        }
    }
    panel.placed.extend(foreground);
}
