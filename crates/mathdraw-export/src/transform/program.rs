//! One input snapshot per operation. Positions refer to leaves in that
//! snapshot and are never interpreted as user-visible resource handles.
use super::{
    edit,
    iso_bands::{Field, Levels},
    paths,
    selection::Site,
    view, Budget, ContourSpec, Edit, Error, Form, IsoBandSpec, PaintView, RdoProfile, Reply, Result, Selection,
};
use mathdraw_core::{Ink, Paint, PaintGroup, PaintIter, PanelLayer, RenderedScene2D, StrokeTrace};
use serde::{Deserialize, Serialize};
use std::sync::Arc;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", deny_unknown_fields)]
pub enum Operation {
    KeepOnly { select: Selection },
    MakeBands { select: Selection, spec: IsoBandSpec },
    MakeContours { select: Selection, spec: ContourSpec },
    SimplifyPaths { select: Selection, profile: RdoProfile },
    Rewrite { select: Selection },
}

impl Operation {
    fn select(&self) -> &Selection {
        match self {
            Self::KeepOnly { select }
            | Self::MakeBands { select, .. }
            | Self::MakeContours { select, .. }
            | Self::SimplifyPaths { select, .. }
            | Self::Rewrite { select } => select,
        }
    }
    fn validate(&self) -> Result<()> {
        match self {
            Self::MakeBands { spec, .. } => Field::Bands(spec).validate(),
            Self::MakeContours { spec, .. } => Field::Contours(spec).validate(),
            Self::SimplifyPaths { profile, .. } => profile.validate(),
            _ => Ok(()),
        }
    }
}

#[derive(Clone, Debug)]
pub struct Occurrence {
    pub path: Vec<usize>,
    pub scene: Arc<RenderedScene2D>,
}

pub struct Transform {
    panels: Vec<Occurrence>,
    operations: Vec<Operation>,
    step: usize,
    threads: usize,
    budget: Budget,
    waiting: Option<Batch>,
}

#[derive(Default)]
struct Batch {
    views: Arc<Vec<PaintView>>,
    traces: Vec<StrokeTrace>,
    changes: Vec<Change>,
}

enum Part {
    Retain(Paint),
    Target(usize),
}

enum Action {
    Replace(Vec<Paint>),
    Modify(Vec<Part>),
}

struct Change {
    panel: usize,
    ordinal: usize,
    action: Action,
}

impl Transform {
    pub fn new(panels: Vec<Occurrence>, operations: Vec<Operation>, limit: usize, threads: usize) -> Result<Self> {
        for (step, op) in operations.iter().enumerate() {
            op.validate().map_err(|e| e.context(format!("operation {step}")))?;
        }
        let mut budget = Budget::new(limit);
        if !operations.is_empty() {
            budget.array::<Operation>("operations", operations.capacity())?;
            budget.array::<Occurrence>("panel placements", panels.capacity())?;
            for panel in &panels {
                budget.array::<usize>("panel address", panel.path.capacity())?;
            }
        }
        Ok(Self { panels, operations, step: 0, threads: threads.max(1), budget, waiting: None })
    }

    pub fn step(&self) -> usize {
        self.step
    }
    pub fn budget(&mut self) -> &mut Budget {
        &mut self.budget
    }

    pub fn finish(self) -> Result<Vec<Occurrence>> {
        if self.step != self.operations.len() {
            return Err(Error::edit("unfinished transaction"));
        }
        Ok(self.panels)
    }

    pub fn advance(&mut self) -> Result<Option<Arc<Vec<PaintView>>>> {
        if self.waiting.is_some() {
            return Err(Error::edit("awaiting edits"));
        }
        while self.step < self.operations.len() {
            let step = self.step;
            if let Some(views) = self.run().map_err(|e| e.context(format!("operation {step}")))? {
                return Ok(Some(views));
            }
        }
        Ok(None)
    }

    pub fn resume(&mut self, step: usize, replies: Vec<Reply>) -> Result<Option<Arc<Vec<PaintView>>>> {
        let batch = self.waiting.take().ok_or_else(|| Error::edit("no pending edits"))?;
        if step != self.step {
            return Err(Error::edit(format!("expected step {}, got {step}", self.step)));
        }
        let edits = edit::validate(&batch.views, replies, &mut self.budget)
            .map_err(|e| e.context(format!("operation {step}")))?;
        self.apply(batch, edits).map_err(|e| e.context(format!("operation {step}")))?;
        self.advance()
    }

    fn run(&mut self) -> Result<Option<Arc<Vec<PaintView>>>> {
        let op = &self.operations[self.step];
        let mut batch = Batch::default();
        for (id, panel) in self.panels.iter().enumerate() {
            batch.collect(id, panel, op, self.threads, &mut self.budget)?;
        }
        if matches!(op, Operation::Rewrite { .. }) && !batch.views.is_empty() {
            let views = batch.views.clone();
            self.waiting = Some(batch);
            return Ok(Some(views));
        }
        let mut edits = self.budget.vector("native edits", batch.views.len())?;
        if let Operation::SimplifyPaths { profile, .. } = op {
            for v in batch.views.iter() {
                let fit = paths::simplify(v.path().unwrap(), *profile, &mut self.budget)
                    .map_err(|e| e.context(format!("panel {:?} {:?}", v.panel, v.source)))?;
                edits.push(fit.map_or(Edit::Keep, |p| Edit::Replace { paths: vec![p] }));
            }
        }
        self.apply(batch, edits)?;
        Ok(None)
    }

    fn apply(&mut self, batch: Batch, mut edits: Vec<Edit>) -> Result<()> {
        let Batch { views, traces, changes } = batch;
        edit::phases(&views, &mut edits, &mut self.budget)?;
        let native = matches!(&self.operations[self.step], Operation::SimplifyPaths { .. });
        let mut ready = self.budget.vector("pending panels", self.panels.len())?;
        ready.resize_with(self.panels.len(), Vec::new);
        for change in changes {
            let vp = self.panels[change.panel].scene.viewport_pt;
            let items = match change.action {
                Action::Replace(ps) => ps,
                Action::Modify(parts) => {
                    let changed = parts.iter().any(|p| matches!(p,Part::Target(i) if !matches!(edits[*i],Edit::Keep)));
                    if !changed {
                        continue;
                    }
                    let data = Output { views: &views, traces: &traces, edits: &mut edits, vp, native };
                    data.replace(parts, &mut self.budget)?
                }
            };
            self.budget.push("paint positions", &mut ready[change.panel], (change.ordinal, items))?;
        }
        for (panel, edits) in self.panels.iter_mut().zip(ready).filter(|(_, e)| !e.is_empty()) {
            let result = replace_scene(&panel.scene, edits, &mut self.budget)?;
            panel.scene = Arc::new(result);
        }
        self.step += 1;
        Ok(())
    }
}

struct Output<'a> {
    views: &'a [PaintView],
    traces: &'a [StrokeTrace],
    edits: &'a mut [Edit],
    vp: (f64, f64),
    native: bool,
}

impl Output<'_> {
    fn replace(self, parts: Vec<Part>, b: &mut Budget) -> Result<Vec<Paint>> {
        let mut out = vec![];
        for part in parts {
            let id = match part {
                Part::Retain(p) => {
                    out.push(p);
                    continue;
                }
                Part::Target(i) => i,
            };
            let v = &self.views[id];
            let edit = std::mem::replace(&mut self.edits[id], Edit::Keep);
            let items = edit::materialize(v, &self.traces[id], edit, self.vp, self.native, b)
                .map_err(|e| e.context(format!("panel {:?} {:?} item {id}", v.panel, v.source)))?;
            for p in items {
                paths::charge_paint(b, &p)?;
                out.push(p);
            }
        }
        Ok(out)
    }
}

impl Batch {
    fn collect(&mut self, id: usize, panel: &Occurrence, op: &Operation, threads: usize, b: &mut Budget) -> Result<()> {
        let mut ordinal = 0;
        for layer in &panel.scene.layers {
            let mut levels = Levels { budget: b, threads, visibility: layer.tuning.max_visibility_memory_bytes };
            for item in PaintIter::new(&layer.surround).chain(PaintIter::new(&layer.paint)) {
                let site = Site { panel: &panel.path, stack: &layer.stack, item };
                let result = self.visit(site, op, &mut levels).map_err(|e| {
                    e.context(format!("panel {:?} stack {:?} {:?}", panel.path, layer.stack, item.source))
                })?;
                if let Some(action) = result {
                    levels.budget.push("selected leaves", &mut self.changes, Change { panel: id, ordinal, action })?;
                }
                ordinal += 1;
            }
        }
        Ok(())
    }

    fn visit(&mut self, site: Site<'_>, op: &Operation, l: &mut Levels<'_>) -> Result<Option<Action>> {
        let forms = site.forms();
        let matched = |form| op.select().matches(site, form);
        if matches!(op, Operation::KeepOnly { .. }) {
            if !forms.is_empty() && forms.iter().copied().all(matched) {
                return Ok(None);
            }
            if !forms.iter().copied().any(matched) {
                return Ok(Some(Action::Replace(vec![])));
            }
            let Ink::Path(p) = &site.item.ink else { unreachable!() };
            let mut kept = site.item.clone();
            let form = if matched(Form::Stroke) { Form::Stroke } else { Form::Fill };
            kept.ink = Ink::Path(Arc::new(view::path_part(p, form)));
            paths::charge_paint(l.budget, &kept)?;
            return Ok(Some(Action::Replace(vec![kept])));
        }
        if !forms.iter().copied().any(matched) {
            return Ok(None);
        }
        let origin = &site.item.source;
        let field = match op {
            Operation::MakeBands { spec, .. } => Some(Field::Bands(spec)),
            Operation::MakeContours { spec, .. } => Some(Field::Contours(spec)),
            _ => None,
        };
        if let Some(field) = field {
            let items = l.apply(&site.item.ink, origin, field)?;
            return Ok(Some(Action::Replace(items)));
        }
        let mut parts = vec![];
        for piece in view::pieces(site, l.budget)? {
            if !matched(piece.form) {
                let super::Content::Path(p) = piece.content else { unreachable!() };
                let mut keep = site.item.clone();
                keep.ink = Ink::Path(Arc::new(p));
                parts.push(Part::Retain(keep));
                continue;
            }
            if matches!(op, Operation::SimplifyPaths { .. }) && piece.form != Form::Stroke {
                return Err(Error::invalid("simplifyPaths requires a stroke"));
            }
            let id = self.views.len();
            let (v, t) = piece.view(id, site, l.budget)?;
            l.budget.push("selected paths", Arc::get_mut(&mut self.views).unwrap(), v)?;
            l.budget.push("stroke constraints", &mut self.traces, t)?;
            l.budget.push("positions", &mut parts, Part::Target(id))?;
        }
        Ok(Some(Action::Modify(parts)))
    }
}

type Replacements = std::iter::Peekable<std::vec::IntoIter<(usize, Vec<Paint>)>>;

fn replace_scene(input: &RenderedScene2D, edits: Vec<(usize, Vec<Paint>)>, b: &mut Budget) -> Result<RenderedScene2D> {
    let mut positions = edits.into_iter().peekable();
    let mut ordinal = 0;
    let mut layers = b.vector("panel layers", input.layers.len())?;
    for layer in &input.layers {
        let surround = replace_items(&layer.surround, &mut ordinal, &mut positions, b)?;
        let paint = replace_items(&layer.paint, &mut ordinal, &mut positions, b)?;
        b.array::<usize>("stack address", layer.stack.len())?;
        layers.push(PanelLayer { stack: layer.stack.clone(), tuning: layer.tuning, surround, paint });
    }
    debug_assert!(positions.next().is_none());
    Ok(RenderedScene2D { layers, viewport_pt: input.viewport_pt })
}

fn replace_items(src: &[Paint], ordinal: &mut usize, edits: &mut Replacements, b: &mut Budget) -> Result<Vec<Paint>> {
    let mut dest = b.vector("ordered paint", src.len())?;
    for p in src.iter().filter(|p| p.visible()) {
        if let Ink::Group(group) = &p.ink {
            let items = replace_items(&group.items, ordinal, edits, b)?;
            if !items.is_empty() {
                let body = PaintGroup { items, clip: group.clip.clone(), rule: group.rule };
                b.push("ordered paint", &mut dest, Paint::group(p.opacity, body))?;
            }
            continue;
        }
        let replacement = edits.next_if(|(at, _)| at == ordinal);
        *ordinal += 1;
        let Some((_, mut items)) = replacement else {
            paths::charge_source(b, &p.source)?;
            b.push("ordered paint", &mut dest, p.clone())?;
            continue;
        };
        if p.opacity < 1. && !items.is_empty() {
            items = vec![Paint::group(p.opacity, PaintGroup::new(items))];
        }
        for item in items {
            b.push("ordered paint", &mut dest, item)?;
        }
    }
    Ok(dest)
}
