//! Per-view accounting for projected surface visibility.
use crate::TransformError;
use std::cell::Cell;
use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RenderError {
    Transform(TransformError),
    Text(crate::text::TextError),
    InvalidRaster(String),
    Uv(&'static str),
    VisibilityBudgetExceeded {
        stage: &'static str,
        used_bytes: usize,
        requested_bytes: usize,
        budget_bytes: usize,
        active_faces: usize,
        fragments: usize,
    },
    InvalidVisibilityRegion,
}

impl From<crate::text::TextError> for RenderError {
    fn from(error: crate::text::TextError) -> Self {
        Self::Text(error)
    }
}

impl From<TransformError> for RenderError {
    fn from(error: TransformError) -> Self {
        Self::Transform(error)
    }
}

impl From<&'static str> for RenderError {
    fn from(code: &'static str) -> Self {
        Self::Uv(code)
    }
}

impl fmt::Display for RenderError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Transform(e) => e.fmt(f),
            Self::Text(e) => e.fmt(f),
            Self::InvalidRaster(message) => write!(f, "invalid raster: {message}"),
            Self::Uv(code) => f.write_str(code),
            Self::InvalidVisibilityRegion => f.write_str("could not triangulate a visible surface region"),
            Self::VisibilityBudgetExceeded { stage, used_bytes, requested_bytes, budget_bytes, active_faces, fragments } =>
                write!(f, "visibility workspace exhausted at {stage}: used={used_bytes} requested={requested_bytes} budget={budget_bytes} bytes, faces={active_faces} fragments={fragments}"),
        }
    }
}

impl std::error::Error for RenderError {}

/// Account for live buffer capacities, not the number of pairs ever visited.
pub struct Workspace {
    limit: usize,
    faces: usize,
    used: Cell<usize>,
    pub peak: Cell<usize>,
    pub fragments: Cell<usize>,
}

impl Workspace {
    pub fn new(limit: usize, faces: usize) -> Self {
        Self { limit, faces, used: Cell::new(0), peak: Cell::new(0), fragments: Cell::new(0) }
    }

    pub fn remaining(&self) -> usize {
        self.limit.saturating_sub(self.used.get())
    }

    fn exhausted(&self, stage: &'static str, requested_bytes: usize) -> RenderError {
        RenderError::VisibilityBudgetExceeded {
            stage,
            used_bytes: self.used.get(),
            requested_bytes,
            budget_bytes: self.limit,
            active_faces: self.faces,
            fragments: self.fragments.get(),
        }
    }

    /// Charge only capacity growth. Refusing a reservation leaves both
    /// the counter and the original vector untouched.
    pub fn reserve<T>(&self, stage: &'static str, v: &mut Vec<T>, extra: usize) -> Result<(), RenderError> {
        let required = v.len().checked_add(extra).ok_or_else(|| self.exhausted(stage, usize::MAX))?;
        let additional = required.saturating_sub(v.capacity());
        if additional == 0 {
            return Ok(());
        }
        let bytes = additional.checked_mul(size_of::<T>()).ok_or_else(|| self.exhausted(stage, usize::MAX))?;
        let used = self.used.get();
        if bytes > self.remaining() || v.try_reserve_exact(extra).is_err() {
            return Err(self.exhausted(stage, bytes));
        }
        self.used.set(used + bytes);
        self.peak.set(self.peak.get().max(self.used.get()));
        Ok(())
    }

    pub fn append<T>(&self, stage: &'static str, to: &mut Vec<T>, mut source: Vec<T>) -> Result<(), RenderError> {
        if to.capacity() == 0 {
            *to = source;
        } else {
            let reservation = self.reserve(stage, to, source.len());
            if reservation.is_ok() {
                to.append(&mut source);
            }
            self.release(source);
            reservation?;
        }
        Ok(())
    }

    pub fn vec<T>(&self, stage: &'static str, len: usize) -> Result<Vec<T>, RenderError> {
        let mut v = Vec::new();
        self.reserve(stage, &mut v, len)?;
        Ok(v)
    }

    pub fn push<T>(&self, stage: &'static str, v: &mut Vec<T>, value: T) -> Result<(), RenderError> {
        if v.len() == v.capacity() {
            let room = self.remaining() / size_of::<T>().max(1);
            self.reserve(stage, v, v.len().min(room).max(1))?;
        }
        v.push(value);
        Ok(())
    }

    pub fn release<T>(&self, v: Vec<T>) {
        let remaining = v
            .capacity()
            .checked_mul(size_of::<T>())
            .and_then(|bytes| self.used.get().checked_sub(bytes))
            .expect("visibility buffer was not reserved by this workspace");
        self.used.set(remaining);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn growth_is_fallible_and_released_capacity_can_be_reused() {
        let work = Workspace::new(32, 7);
        let mut v = work.vec::<u64>("test", 3).unwrap();
        v.extend([1, 2, 3]);
        let other = work.vec::<u8>("test", 8).unwrap();
        assert!(matches!(
            work.push("test", &mut v, 4),
            Err(RenderError::VisibilityBudgetExceeded { used_bytes: 32, requested_bytes: 8, active_faces: 7, .. })
        ));
        assert_eq!(v, [1, 2, 3]);
        work.release(other);
        work.push("test", &mut v, 4).unwrap();
        assert!(work.reserve("test", &mut v, usize::MAX).is_err());
        work.release(v);
        assert_eq!(work.used.get(), 0);
        assert_eq!(work.peak.get(), 32);
    }

    #[test]
    fn a_failed_append_refunds_the_consumed_source_and_preserves_the_destination() {
        let work = Workspace::new(16, 1);
        let mut dst = work.vec("destination", 1).unwrap();
        let mut src = work.vec("source", 1).unwrap();
        dst.push(1_u64);
        src.push(2_u64);
        assert!(matches!(
            work.append("merge", &mut dst, src),
            Err(RenderError::VisibilityBudgetExceeded { used_bytes: 16, requested_bytes: 8, .. })
        ));
        assert_eq!(dst, [1]);
        assert_eq!(work.remaining(), 8);
        work.push("reuse", &mut dst, 3).unwrap();
        work.release(dst);
        assert_eq!(work.remaining(), 16);
    }

    #[test]
    fn allocation_failure_is_a_structured_error_even_with_an_unlimited_budget() {
        let result = Workspace::new(usize::MAX, 0).vec::<u8>("allocation", usize::MAX);
        assert!(matches!(result, Err(RenderError::VisibilityBudgetExceeded { stage: "allocation", .. })));
    }
}
