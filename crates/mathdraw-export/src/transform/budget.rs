//! Reservations for one transaction. Shared input resources are borrowed.
use super::{Error, Result};

#[derive(Debug)]
pub struct Budget {
    limit: usize,
    used: usize,
    pub peak: usize,
}

impl Budget {
    pub fn new(limit: usize) -> Self {
        Self { limit, used: 0, peak: 0 }
    }

    pub fn remaining(&self) -> usize {
        self.limit - self.used
    }

    pub fn check(&self, what: &str, bytes: usize) -> Result<()> {
        if bytes > self.remaining() {
            return Err(Error::budget(format!(
                "{what}: required={bytes} available={} budget={} bytes",
                self.remaining(),
                self.limit
            )));
        }
        Ok(())
    }

    pub fn charge(&mut self, what: &str, bytes: usize) -> Result<()> {
        self.check(what, bytes)?;
        self.used += bytes;
        self.peak = self.peak.max(self.used);
        Ok(())
    }

    pub fn array<T>(&mut self, what: &str, n: usize) -> Result<()> {
        self.charge(what, bytes::<T>(n)?)
    }

    pub fn vector<T>(&mut self, what: &str, n: usize) -> Result<Vec<T>> {
        self.array::<T>(what, n)?;
        let mut items = Vec::new();
        items.try_reserve_exact(n).map_err(|e| Error::budget(format!("{what}: {e}")))?;
        self.array::<T>(what, items.capacity() - n)?;
        Ok(items)
    }

    pub fn push<T>(&mut self, what: &str, to: &mut Vec<T>, value: T) -> Result<()> {
        if to.len() == to.capacity() {
            let cap = to.capacity();
            let extra = cap.max(1).min((self.remaining() / size_of::<T>().max(1)).max(1));
            self.check(what, bytes::<T>(extra)?)?;
            to.try_reserve_exact(extra).map_err(|e| Error::budget(format!("{what}: {e}")))?;
            self.array::<T>(what, to.capacity() - cap)?;
        }
        to.push(value);
        Ok(())
    }

    /// Scratch storage is reusable when its owner finishes.
    pub fn mark(&self) -> usize {
        self.used
    }
    pub fn release_to(&mut self, mark: usize) {
        debug_assert!(mark <= self.used);
        self.used = mark;
    }

    pub fn transient(&mut self, what: &str, bytes: usize) -> Result<()> {
        let mark = self.mark();
        self.charge(what, bytes)?;
        self.release_to(mark);
        Ok(())
    }
}

pub fn bytes<T>(n: usize) -> Result<usize> {
    n.checked_mul(size_of::<T>()).ok_or_else(|| Error::budget("array size overflow"))
}
