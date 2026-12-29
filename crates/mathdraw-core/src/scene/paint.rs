//! Ordered, immutable panel content. Projection slots are consumed during assembly.
use super::*;
use crate::{FillRule as PathRule, Path2DItem, PathCmd, StampedAsset2D, TransparencyMode};
use serde::{Deserialize, Serialize};
use std::sync::Arc;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "kind", content = "index")]
pub enum SourceNode {
    Mesh(usize),
    Curve(usize),
    Wrapped(usize),
    Marker(usize),
    Label(usize),
    Overlay(usize),
    Panel,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum PaintRole {
    Surface,
    Edge,
    Outline,
    Curve,
    Marker,
    Decal,
    Label,
    Overlay,
    Background,
    Frame,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Pen {
    None,
    Visible,
    InScene,
    AboveFills,
}

impl Pen {
    pub(super) fn stroke(hidden: bool, style: Option<&HiddenStroke>) -> Self {
        match (hidden, style) {
            (true, Some(HiddenStroke::AboveFills(_))) => Self::AboveFills,
            (true, Some(HiddenStroke::InScene(_))) => Self::InScene,
            _ => Self::Visible,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Source {
    pub node: SourceNode,
    pub role: PaintRole,
    pub pen: Pen,
    pub child: Vec<usize>,
    pub derived: Vec<usize>,
}

impl Source {
    pub fn new(node: SourceNode, role: PaintRole) -> Self {
        Self { node, role, pen: Pen::None, child: Vec::new(), derived: Vec::new() }
    }

    pub fn with_pen(mut self, pen: Pen) -> Self {
        self.pen = pen;
        self
    }

    pub fn child(&self, index: usize) -> Self {
        let mut source = self.clone();
        source.child.push(index);
        source
    }

    pub fn derived(&self, index: usize) -> Self {
        let mut source = self.clone();
        source.derived.push(index);
        source
    }
}

#[derive(Clone, Debug)]
pub struct Sheet {
    pub mesh: Arc<ProjectedMesh2D>,
    pub front: bool,
}

impl Sheet {
    pub fn triangles(&self) -> &[ProjectedTri2D] {
        if self.front {
            &self.mesh.front_tris
        } else {
            &self.mesh.back_tris
        }
    }

    pub fn edges(&self) -> &[ProjectedEdge2D] {
        if self.front {
            &self.mesh.front_mesh_edges
        } else {
            &self.mesh.back_mesh_edges
        }
    }

    pub fn contours(&self) -> &[ClipContour2D] {
        if self.front {
            &self.mesh.front_clip_contours
        } else {
            &self.mesh.back_clip_contours
        }
    }

    /// Sheet and object opacity already belongs to a parent group.
    pub fn alpha(&self) -> f32 {
        let mat = &self.mesh.material;
        if mat.transparency == TransparencyMode::PerFacet {
            mat.base_color.a
        } else {
            1.
        }
    }

    fn append(&self, dest: &mut Vec<Paint>, source: &Source) {
        let mat = &self.mesh.material;
        let group = mat.transparency == TransparencyMode::PerSheetGroup && mat.base_color.a < 1.;
        let edges = mat.mesh_edge.is_some() && !self.edges().is_empty();
        if self.triangles().is_empty() && !edges {
            return;
        }
        let mut items = Vec::new();
        let target = if group { &mut items } else { &mut *dest };
        if !self.triangles().is_empty() {
            target.push(Paint::new(source.clone(), Ink::Surface(self.clone())));
        }
        if edges {
            let mut edge = source.clone();
            if edge.role == PaintRole::Surface {
                edge.role = PaintRole::Edge;
            }
            target.push(Paint::new(edge.with_pen(Pen::Visible), Ink::Edges(self.clone())));
        }
        if group {
            let mut body = PaintGroup::new(items);
            if edges && !self.contours().is_empty() {
                body.clip = Some(Arc::new(contour_path(self.contours())));
                body.rule = PathRule::EvenOdd;
            }
            dest.push(Paint::group(mat.base_color.a, body));
        }
    }
}

pub fn contour_path(contours: &[ClipContour2D]) -> Vec<PathCmd> {
    let mut path = Vec::new();
    for contour in contours {
        let Some((first, rest)) = contour.points.split_first() else { continue };
        path.push(PathCmd::MoveTo { x: first.x, y: first.y });
        path.extend(rest.iter().map(|p| PathCmd::LineTo { x: p.x, y: p.y }));
        path.push(PathCmd::Close);
    }
    path
}

#[derive(Clone, Debug)]
pub struct PaintGroup {
    pub clip: Option<Arc<Vec<PathCmd>>>,
    pub rule: PathRule,
    pub items: Vec<Paint>,
}

impl PaintGroup {
    pub fn new(items: Vec<Paint>) -> Self {
        Self { clip: None, rule: PathRule::NonZero, items }
    }
}

/// A threshold is stored once. Bands are painted from low to high.
/// An edit sees the part of each threshold left uncovered by higher ones.
#[derive(Clone, Debug)]
pub struct Band {
    pub level: usize,
    pub levels: usize,
    pub range: [f64; 2],
    pub path: Path2DItem,
}

#[derive(Clone, Debug, Default)]
pub struct StrokeTrace {
    pub span: StrokeSpan,
    pub limits: StrokeLimits,
}

#[derive(Clone, Debug)]
pub enum Ink {
    Bands(Arc<Vec<Band>>),
    Surface(Sheet),
    Edges(Sheet),
    Polys(Arc<Vec<ProjectedPoly2D>>),
    Raster(Arc<ProjectedRaster2D>),
    Curve(Arc<ProjectedCurve2D>),
    Outline(Arc<ProjectedOutline2D>),
    Path(Arc<Path2DItem>),
    Stamp(Arc<StampedAsset2D>),
    Triangles(Arc<Vec<ProjectedTri2D>>),
    Group(PaintGroup),
}

#[derive(Clone, Debug)]
pub struct Paint {
    pub source: Source,
    pub opacity: f32,
    pub ink: Ink,
    pub trace: Option<Arc<StrokeTrace>>,
}

impl Paint {
    pub fn new(source: Source, ink: Ink) -> Self {
        Self { source, opacity: 1., ink, trace: None }
    }

    pub fn group(opacity: f32, group: PaintGroup) -> Self {
        Self {
            source: Source::new(SourceNode::Panel, PaintRole::Overlay),
            opacity,
            ink: Ink::Group(group),
            trace: None,
        }
    }

    pub fn visible(&self) -> bool {
        self.opacity > 0. && !matches!(&self.ink, Ink::Group(g) if g.clip.as_ref().is_some_and(|p| p.is_empty()))
    }

    fn overlay(source: Source, layer: Overlay2DLayer) -> Self {
        let items = layer
            .nodes
            .into_iter()
            .enumerate()
            .map(|(index, node)| {
                let origin = source.child(index);
                let ink = match node {
                    OverlayNode::Group(inner) => return Self::overlay(origin, inner),
                    OverlayNode::Path(item) => Ink::Path(Arc::new(item)),
                    OverlayNode::Stamp(stamp) => Ink::Stamp(Arc::new(stamp)),
                    OverlayNode::TriBatch(tris) => Ink::Triangles(Arc::new(tris)),
                };
                Paint::new(origin, ink)
            })
            .collect();
        let group = PaintGroup { clip: layer.clip_cmds.map(Arc::new), rule: layer.clip_rule, items };
        Self { source, opacity: layer.opacity, ink: Ink::Group(group), trace: None }
    }
}

#[derive(Clone, Debug)]
pub struct PanelLayer {
    pub stack: Vec<usize>,
    pub tuning: TuningSpec,
    /// Background and frame are painted before entering the viewport clip.
    pub surround: Vec<Paint>,
    pub paint: Vec<Paint>,
}

#[derive(Clone, Debug)]
pub struct RenderedScene2D {
    pub viewport_pt: (f64, f64),
    pub layers: Vec<PanelLayer>,
}

fn rectangle((w, h): (f64, f64), fill: Option<ColorRgba>, stroke: Option<StrokeStyle>) -> Ink {
    Ink::Path(Arc::new(Path2DItem {
        cmds: vec![
            PathCmd::MoveTo { x: 0., y: 0. },
            PathCmd::LineTo { x: w, y: 0. },
            PathCmd::LineTo { x: w, y: h },
            PathCmd::LineTo { x: 0., y: h },
            PathCmd::Close,
        ],
        fill,
        stroke,
        fill_rule: PathRule::NonZero,
        dash_offset_pt: 0.,
    }))
}

impl RenderedScene2D {
    pub fn new(viewport_pt: (f64, f64), tuning: TuningSpec, background: Option<ColorRgba>) -> Self {
        let mut surround = Vec::new();
        if let Some(bg) = background {
            let source = Source::new(SourceNode::Panel, PaintRole::Background);
            surround.push(Paint::new(source, rectangle(viewport_pt, Some(bg), None)));
        }
        if tuning.panel_border_width_pt > 0. {
            let source = Source::new(SourceNode::Panel, PaintRole::Frame);
            let color = ColorRgba::rgb(214. / 255., 219. / 255., 227. / 255.);
            let pen = StrokeStyle {
                line_cap: crate::LineCap::Butt,
                line_join: crate::LineJoin::Miter,
                ..StrokeStyle::solid(color, tuning.panel_border_width_pt)
            };
            surround.push(Paint::new(source, rectangle(viewport_pt, None, Some(pen))));
        }
        let layer = PanelLayer { stack: Vec::new(), tuning, surround, paint: Vec::new() };
        Self { viewport_pt, layers: vec![layer] }
    }

    pub fn empty(viewport_pt: (f64, f64)) -> Self {
        Self::new(viewport_pt, TuningSpec::default(), None)
    }

    pub fn set_background(&mut self, color: ColorRgba) {
        let source = Source::new(SourceNode::Panel, PaintRole::Background);
        let item = Paint::new(source, rectangle(self.viewport_pt, Some(color), None));
        let surround = &mut self.layers[0].surround;
        surround.retain(|p| p.source.role != PaintRole::Background);
        surround.insert(0, item);
    }

    pub fn push_overlay(&mut self, layer: Overlay2DLayer) {
        let paint = &mut self.layers.last_mut().expect("non-empty panel").paint;
        let index = paint
            .iter()
            .filter_map(|p| match p.source.node {
                SourceNode::Overlay(i) => Some(i + 1),
                _ => None,
            })
            .max()
            .unwrap_or(0);
        let source = Source::new(SourceNode::Overlay(index), PaintRole::Overlay);
        paint.push(Paint::overlay(source, layer));
    }

    pub fn from_meshes(vp: (f64, f64), meshes: Vec<ProjectedMesh2D>, tuning: TuningSpec) -> Self {
        Projection::new(vp).assemble(meshes, tuning, None, |i| Source::new(SourceNode::Mesh(i), PaintRole::Surface))
    }

    /// Projected resources in order of first use within each placement.
    pub fn meshes(&self) -> impl Iterator<Item = &ProjectedMesh2D> {
        self.layers.iter().flat_map(|layer| {
            let mut last = None;
            PaintIter::new(&layer.paint).filter_map(move |p| {
                let (Ink::Surface(s) | Ink::Edges(s)) = &p.ink else { return None };
                let id = Arc::as_ptr(&s.mesh);
                (last.replace(id) != Some(id)).then_some(s.mesh.as_ref())
            })
        })
    }

    pub fn curves(&self) -> impl Iterator<Item = &ProjectedCurve2D> {
        self.leaves().filter_map(|p| match &p.ink {
            Ink::Curve(c) => Some(c.as_ref()),
            _ => None,
        })
    }
    pub fn outlines(&self) -> impl Iterator<Item = &ProjectedOutline2D> {
        self.leaves().filter_map(|p| match &p.ink {
            Ink::Outline(o) => Some(o.as_ref()),
            _ => None,
        })
    }
    pub fn polygons(&self) -> impl Iterator<Item = &ProjectedPoly2D> {
        self.leaves()
            .filter_map(|p| match &p.ink {
                Ink::Polys(ps) => Some(ps.iter()),
                _ => None,
            })
            .flatten()
    }
    pub fn rasters(&self) -> impl Iterator<Item = &ProjectedRaster2D> {
        self.leaves().filter_map(|p| match &p.ink {
            Ink::Raster(r) => Some(r.as_ref()),
            _ => None,
        })
    }

    pub fn leaves(&self) -> impl Iterator<Item = &Paint> {
        self.layers.iter().flat_map(|layer| PaintIter::new(&layer.paint))
    }
}

pub struct PaintIter<'a> {
    stack: Vec<std::slice::Iter<'a, Paint>>,
}

impl<'a> PaintIter<'a> {
    pub fn new(items: &'a [Paint]) -> Self {
        Self { stack: vec![items.iter()] }
    }
}

impl<'a> Iterator for PaintIter<'a> {
    type Item = &'a Paint;
    fn next(&mut self) -> Option<Self::Item> {
        loop {
            let Some(item) = self.stack.last_mut()?.next() else {
                self.stack.pop();
                continue;
            };
            if !item.visible() {
                continue;
            }
            if let Ink::Group(g) = &item.ink {
                self.stack.push(g.items.iter());
            } else {
                return Some(item);
            }
        }
    }
}
pub(crate) struct Projection {
    pub viewport_pt: (f64, f64),
    pub placed: Vec<(usize, Paint)>,
    pub labels: Vec<Paint>,
}

impl Projection {
    pub fn new(viewport_pt: (f64, f64)) -> Self {
        Self { viewport_pt, placed: vec![], labels: vec![] }
    }

    pub fn place(&mut self, before: usize, source: Source, opacity: f32, ink: Ink) {
        self.placed.push((before, Paint { source, opacity, ink, trace: None }));
    }

    pub(super) fn assemble(
        mut self,
        meshes: Vec<ProjectedMesh2D>,
        tuning: TuningSpec,
        background: Option<ColorRgba>,
        source_for: impl Fn(usize) -> Source,
    ) -> RenderedScene2D {
        self.placed.sort_by_key(|(slot, _)| *slot);
        let mut queued = self.placed.into_iter().peekable();
        let mut panel = RenderedScene2D::new(self.viewport_pt, tuning, background);
        let items = &mut panel.layers[0].paint;
        for (i, mesh) in meshes.into_iter().enumerate() {
            let source = source_for(mesh.source_mesh);
            let mesh = Arc::new(mesh);
            let alpha = mesh.material.base_color.a;
            let whole = mesh.material.transparency == TransparencyMode::WholeObjectGroup && alpha < 1.;
            let mut body = Vec::new();
            for front in [false, true] {
                let slot = 2 * i + usize::from(front);
                while let Some((_, item)) = queued.next_if(|(s, _)| *s <= slot) {
                    items.push(item);
                }
                let dest = if whole { &mut body } else { &mut *items };
                Sheet { mesh: mesh.clone(), front }.append(dest, &source);
            }
            if !body.is_empty() {
                items.push(Paint::group(alpha, PaintGroup::new(body)));
            }
        }
        items.extend(queued.map(|(_, item)| item));
        items.append(&mut self.labels);
        panel
    }
}
