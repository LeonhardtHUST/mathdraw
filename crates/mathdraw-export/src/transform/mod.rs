//! Operations on immutable, ordered panel content.
use mathdraw_core::tolerance::transform as tol;
use mathdraw_core::RenderedScene2D;

/// Stack occurrences are independent, while native resources stay shared.
pub fn stack_scenes(scenes: &[&RenderedScene2D]) -> std::result::Result<RenderedScene2D, String> {
    let first = scenes.first().ok_or("stack_scenes requires at least one panel")?;
    let (w, h) = first.viewport_pt;
    let mut layers = Vec::new();
    for (index, scene) in scenes.iter().enumerate() {
        if (scene.viewport_pt.0 - w).abs() > tol::VIEWPORT_MATCH_EPS
            || (scene.viewport_pt.1 - h).abs() > tol::VIEWPORT_MATCH_EPS
        {
            return Err(format!("stack_scenes viewport mismatch at index {index}: expected {w}x{h}"));
        }
        for layer in &scene.layers {
            let mut copy = layer.clone();
            copy.stack.insert(0, index);
            layers.push(copy);
        }
    }
    Ok(RenderedScene2D { viewport_pt: first.viewport_pt, layers })
}

mod budget;
mod rdo_fit;
pub use budget::Budget;
pub use rdo_fit::RdoProfile;

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Debug)]
pub struct Error {
    pub code: &'static str,
    pub message: String,
}

impl Error {
    fn new(code: &'static str, msg: impl Into<String>) -> Self {
        Self { code, message: msg.into() }
    }
    fn invalid(msg: impl Into<String>) -> Self {
        Self::new("INVALID_TRANSFORM_INPUT", msg)
    }
    fn budget(msg: impl Into<String>) -> Self {
        Self::new("TRANSFORM_BUDGET_EXCEEDED", msg)
    }
    fn edit(msg: impl Into<String>) -> Self {
        Self::new("INVALID_TRANSFORM_EDIT", msg)
    }
    fn context(mut self, detail: impl std::fmt::Display) -> Self {
        self.message = format!("{detail}: {}", self.message);
        self
    }
}

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}
impl std::error::Error for Error {}
mod iso_bands;
mod paths;
mod selection;
pub use iso_bands::{ContourSpec, IsoBandSpec, ScalarChannel};
pub use selection::{Form, Selection};
mod edit;
mod program;
mod view;
pub use edit::{Edit, Reply};
pub use program::{Occurrence, Operation, Transform};
pub use view::{BandView, Content, PaintView};
