//! A continuation belongs to one connection's lexical scope. No cache guard
//! survives projection lookup or is held while evaluating a client callback.
use super::DaemonShared;
use crate::cache::{hash_serde, DaemonCache};
use crate::protocol::{Diagram2DRef, EngineError, RpcResponse, TransformAction};
use crate::scopes::Scope;
use mathdraw_export::transform::{Error, Occurrence, Operation, Transform};
use std::collections::HashSet;
use std::hash::{DefaultHasher, Hasher};
use std::io::{self, Write};
use std::sync::{atomic::Ordering, Arc};

type Result<T> = std::result::Result<T, EngineError>;

impl From<Error> for EngineError {
    fn from(e: Error) -> Self {
        Self::new(e.code, e.message)
    }
}

pub(crate) struct Pending {
    token: u64,
    diagram: Diagram2DRef,
    transform: Transform,
    fingerprint: u64,
}

#[derive(Default)]
struct Measure {
    len: usize,
    hash: DefaultHasher,
}

impl Write for Measure {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.len = self.len.checked_add(buf.len()).ok_or_else(|| io::Error::other("message length overflow"))?;
        self.hash.write(buf);
        Ok(buf.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn measure(message: &impl serde::Serialize) -> Result<Measure> {
    let mut count = Measure::default();
    rmp_serde::encode::write_named(&mut count, message).map_err(|e| EngineError::new("ENCODE_ERROR", e.to_string()))?;
    if count.len > crate::server::FRAME_BYTES {
        return Err(EngineError::new(
            "RPC_LIMIT",
            format!("required={} available={} bytes", count.len, crate::server::FRAME_BYTES),
        ));
    }
    Ok(count)
}

fn collect(input: &mut Diagram2DRef, cache: &mut DaemonCache) -> Result<Vec<Occurrence>> {
    let mut panels = Vec::new();
    super::handles::panels(input, &mut vec![], &mut |path, vp, &mut id| {
        cache.touch(id);
        let scene =
            cache.panel_arc(id).ok_or_else(|| EngineError::new("INVALID_PANEL", format!("missing panel {}", id.0)))?;
        if scene.viewport_pt != vp {
            return Err(EngineError::new("INVALID_PANEL", format!("viewport mismatch at {path:?}")));
        }
        panels.try_reserve_exact(1).map_err(|e| EngineError::new("TRANSFORM_BUDGET_EXCEEDED", e.to_string()))?;
        panels.push(Occurrence { path: path.to_vec(), scene });
        Ok(())
    })?;
    Ok(panels)
}

impl Pending {
    fn start(
        mut diagram: Diagram2DRef,
        ops: Vec<Operation>,
        limit: Option<usize>,
        shared: &DaemonShared,
    ) -> Result<Self> {
        let panels = collect(&mut diagram, &mut shared.cache.lock().unwrap())?;
        let bytes = measure(&(&diagram, &ops))?;
        let jobs = shared.active_transform_jobs.load(Ordering::Acquire).max(1);
        let cores = std::thread::available_parallelism().map_or(1, usize::from);
        let empty = ops.is_empty();
        let ceiling = shared.transform_bytes;
        let limit = limit.map_or(ceiling, |client| client.min(ceiling));
        let mut transform = Transform::new(panels, ops, limit, cores / jobs)?;
        if !empty {
            transform.budget().charge("transform inputs", bytes.len)?;
        }
        Ok(Self { token: 0, diagram, transform, fingerprint: bytes.hash.finish() })
    }

    fn publish(self, cache: &mut DaemonCache, scope: &mut Scope) -> Result<RpcResponse> {
        let panels = self.transform.finish()?;
        let mut diagram = self.diagram;
        let mut local = HashSet::new();
        let mut results = panels.into_iter();
        let status = super::handles::panels(&mut diagram, &mut vec![], &mut |at, _, id| {
            let Occurrence { path, scene } = results.next().expect("one result per placement");
            debug_assert_eq!(at, path);
            if cache.panel_arc(*id).is_some_and(|src| Arc::ptr_eq(&src, &scene)) {
                return Ok(());
            }
            let hash = hash_serde(&(self.fingerprint, path));
            *id = cache.insert_scoped_panel(scene, hash, &mut local)?;
            Ok(())
        });
        if let Err(e) = status {
            cache.unpin_session(&mut local);
            return Err(e);
        }
        scope.pins.extend(local);
        Ok(RpcResponse::Done { diagram })
    }
}

fn execute(action: TransformAction, shared: &DaemonShared, scope: &mut Scope) -> Result<RpcResponse> {
    let (mut state, views) = match action {
        TransformAction::Start { diagram, operations, budget } => {
            if scope.pending.is_some() {
                return Err(EngineError::new("INVALID_TRANSFORM_EDIT", "pending operation in this scope"));
            }
            let mut state = Pending::start(diagram, operations, budget, shared)?;
            let views = state.transform.advance()?;
            (state, views)
        }
        TransformAction::Resume { token, step, edits } => {
            let mut state = scope
                .pending
                .take()
                .filter(|p| p.token == token)
                .ok_or_else(|| EngineError::new("INVALID_TRANSFORM_EDIT", "unknown or expired continuation"))?;
            let input = measure(&edits)?;
            state.transform.budget().charge("returned MessagePack", input.len)?;
            let views = state.transform.resume(step, edits)?;
            state.fingerprint = hash_serde(&(state.fingerprint, step, input.hash.finish()));
            (state, views)
        }
    };
    let Some(items) = views else {
        if std::env::var_os("MATHDRAW_PROFILE").is_some() {
            eprintln!(
                "profile transform_steps={} transform_peak_bytes={}",
                state.transform.step(),
                state.transform.budget().peak
            );
        }
        return state.publish(&mut shared.cache.lock().unwrap(), scope);
    };
    state.token = shared.cache.lock().unwrap().fresh_id().0;
    let step = state.transform.step();
    let count = items.len();
    let response = RpcResponse::Items { token: state.token, step, items };
    let bytes = measure(&response)?.len;
    state.transform.budget().transient("callback MessagePack", bytes)?;
    if std::env::var_os("MATHDRAW_PROFILE").is_some() {
        eprintln!("profile transform_step={step} transform_items={count} response_bytes={bytes}");
    }
    scope.pending = Some(state);
    Ok(response)
}

pub(super) fn dispatch(action: TransformAction, shared: &DaemonShared, scope: &mut Scope) -> RpcResponse {
    shared.active_transform_jobs.fetch_add(1, Ordering::AcqRel);
    let result = execute(action, shared, scope);
    shared.active_transform_jobs.fetch_sub(1, Ordering::AcqRel);
    match result {
        Ok(response) => response,
        Err(error) => {
            scope.pending = None;
            RpcResponse::Err { error }
        }
    }
}
