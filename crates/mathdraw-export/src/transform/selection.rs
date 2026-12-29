//! Finite selectors use source identity, occurrence and current paint independently.
use mathdraw_core::{Ink, Paint, PaintRole, Pen, SourceNode, StampContent};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Form {
    Mesh,
    Stroke,
    Fill,
    Band,
    Stamp,
    Raster,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", deny_unknown_fields)]
pub enum Selection {
    All { items: Vec<Selection> },
    Any { items: Vec<Selection> },
    Except { item: Box<Selection> },
    Panel { path: Vec<usize> },
    Stack { path: Vec<usize> },
    Node { node: SourceNode },
    Child { path: Vec<usize> },
    Roles { roles: Vec<PaintRole> },
    Form { form: Form },
    Pen { pen: Pen },
}

#[derive(Clone, Copy)]
pub(super) struct Site<'a> {
    pub panel: &'a [usize],
    pub stack: &'a [usize],
    pub item: &'a Paint,
}

impl Site<'_> {
    pub fn forms(self) -> &'static [Form] {
        use Form::*;
        match &self.item.ink {
            Ink::Group(_) => &[],
            Ink::Surface(_) | Ink::Triangles(_) => &[Mesh],
            Ink::Bands(_) => &[Band],
            Ink::Edges(_) | Ink::Outline(_) => &[Stroke],
            Ink::Curve(c) if !c.segments.iter().any(|s| s.visible) => &[],
            Ink::Curve(_) => &[Stroke],
            Ink::Polys(_) => &[Fill],
            Ink::Raster(_) => &[Raster],
            Ink::Stamp(s) if matches!(s.content, StampContent::Raster(_)) => &[Raster],
            Ink::Stamp(_) => &[Stamp],
            Ink::Path(p) => match (p.fill.is_some(), p.stroke.is_some()) {
                (true, true) => &[Fill, Stroke],
                (true, false) => &[Fill],
                (false, true) => &[Stroke],
                (false, false) => &[],
            },
        }
    }
}

impl Selection {
    pub(super) fn matches(&self, site: Site<'_>, current: Form) -> bool {
        let src = &site.item.source;
        match self {
            Self::All { items } => items.iter().all(|s| s.matches(site, current)),
            Self::Any { items } => items.iter().any(|s| s.matches(site, current)),
            Self::Except { item } => !item.matches(site, current),
            Self::Panel { path } => site.panel == path,
            Self::Stack { path } => site.stack == path,
            Self::Node { node } => src.node == *node,
            Self::Child { path } => src.child == *path,
            Self::Roles { roles } => roles.contains(&src.role),
            Self::Form { form } => *form == current,
            Self::Pen { pen } => src.pen == *pen,
        }
    }
}
