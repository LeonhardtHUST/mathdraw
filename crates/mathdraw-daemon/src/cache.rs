use crate::dispatch::prepared::PreparedScene;
use crate::protocol::EngineError;
use mathdraw_core::text::{FontInstance, FontSpec, GlyphRun};
use mathdraw_core::StampContent;
use std::collections::hash_map::DefaultHasher;
use std::collections::{HashMap, HashSet};
use std::hash::{Hash, Hasher};
use std::sync::{Arc, Weak};

use mathdraw_core::scene::RenderedScene2D;
use mathdraw_core::{Asset2D, GeomHandle, PdfDocData, Region2Data, TriMesh3D, WrappedAsset3D, WrappedPolygon3D};

/// Content-addressed operator cache key persisting across ghcid reloads.
#[derive(Hash, Eq, PartialEq, Clone, Debug)]
pub struct OpCacheKey {
    pub op_name: &'static str,
    pub input_hashes: Vec<u64>,
    pub params_hash: u64,
}

/// Cache-level ledger entry for a deduplicated shared `Arc` allocation.
#[derive(Clone, Copy, Debug)]
struct SharedResourceEntry {
    bytes: usize,
    ref_count: usize,
}

/// Metadata tracking own vs shared memory footprint, session pinning, and LRU recency.
#[derive(Clone, Debug)]
pub struct CacheEntryMeta {
    pub handle: GeomHandle,
    pub own_bytes: usize,
    pub shared_keys: Vec<usize>,
    pub pin_count: u32,
    pub last_used_tick: u64,
}

/// Byte-budgeted LRU cache configuration (defaults to 512 MB per docs/ARCHITECTURE.md).
#[derive(Clone, Copy, Debug)]
pub struct DaemonCacheConfig {
    pub max_bytes: usize,
}

impl Default for DaemonCacheConfig {
    fn default() -> Self {
        Self { max_bytes: 512 * 1024 * 1024 }
    }
}

#[derive(Clone, Debug)]
pub struct CachedCurveBranches {
    pub branches: Vec<Vec<[f64; 3]>>,
    pub singularities: Vec<[f64; 3]>,
    pub backend: String,
    pub completeness: mathdraw_cas_worker::Completeness,
}

pub enum CachedPayload {
    Run(Arc<GlyphRun>),
    Mesh(Arc<TriMesh3D>),
    WrappedAsset(std::sync::Arc<mathdraw_core::Decal>),
    Asset2D(Asset2D),
    PdfDoc(PdfDocData),
    RenderedPanel(Arc<RenderedScene2D>),
    CurveBranches(CachedCurveBranches),
    Region2(Region2Data),
    Prepared(std::sync::Arc<PreparedScene>),
    ScopedPanel(Arc<RenderedScene2D>),
}

pub struct DaemonCache {
    config: DaemonCacheConfig,
    next_handle: u64,
    tick: u64,
    own_bytes_total: usize,
    shared_bytes_total: usize,
    font_pool: HashMap<[u8; 32], Weak<FontInstance>>,
    recent_file: Weak<FontInstance>,
    shared_ledger: HashMap<usize, SharedResourceEntry>,
    entries: HashMap<GeomHandle, CachedPayload>,
    meta: HashMap<GeomHandle, CacheEntryMeta>,
    handle_hashes: HashMap<GeomHandle, u64>,
    op_index: HashMap<OpCacheKey, Vec<GeomHandle>>,
}

pub fn hash_bytes(bytes: &[u8]) -> u64 {
    let mut hasher = DefaultHasher::new();
    bytes.hash(&mut hasher);
    hasher.finish() & (u64::MAX >> 1)
}

pub(crate) fn hash_serde<T: serde::Serialize>(val: &T) -> u64 {
    match rmp_serde::to_vec(val) {
        Ok(bytes) => hash_bytes(&bytes),
        Err(_) => {
            // High-bit hashes are uncacheable. Never alias an encodable key or a later failure.
            use std::sync::atomic::{AtomicU64, Ordering};
            static NONCE: AtomicU64 = AtomicU64::new(1 << 63);
            NONCE.fetch_add(1, Ordering::Relaxed)
        }
    }
}

fn estimate_wrapped_bytes(poly: &WrappedPolygon3D) -> usize {
    let v_bytes =
        bytes(&poly.vertices_3d) + bytes(&poly.normals_3d) + bytes(&poly.uv_vertices) + bytes(&poly.boundary_loop);
    let t_bytes = bytes(&poly.triangles);
    (v_bytes + t_bytes).max(128)
}

fn estimate_wrapped_asset_bytes(wa: &WrappedAsset3D) -> usize {
    match wa {
        WrappedAsset3D::Polys(ps) => ps.iter().map(estimate_wrapped_bytes).sum::<usize>().max(128),
        WrappedAsset3D::Raster(r) => (bytes(&r.image.rgba)
            + bytes(&r.vertices_3d)
            + bytes(&r.normals_3d)
            + bytes(&r.uv_norm)
            + bytes(&r.triangles))
        .max(256),
    }
}

fn estimate_asset_bytes(a: &Asset2D) -> usize {
    match a {
        Asset2D::Text(_) => size_of::<Asset2D>(),
        Asset2D::Vector { shapes, .. } => shapes_bytes(shapes).max(256),
        Asset2D::Raster { image, .. } => image.rgba.len().max(256),
    }
}

fn estimate_region2_bytes(r: &Region2Data) -> usize {
    let pts: usize = r.components.iter().map(|c| c.outer.len() + c.holes.iter().map(Vec::len).sum::<usize>()).sum();
    (pts * 16 + r.components.len() * 64).max(128)
}

fn estimate_branches_bytes(res: &CachedCurveBranches) -> usize {
    let pts: usize = res.branches.iter().map(|b| b.len()).sum();
    ((pts + res.singularities.len()) * 24).max(128)
}

fn bytes<T>(items: &Vec<T>) -> usize {
    items.capacity() * std::mem::size_of::<T>()
}

fn shapes_bytes(shapes: &Vec<mathdraw_core::VectorShape2D>) -> usize {
    bytes(shapes)
        + shapes
            .iter()
            .map(|s| bytes(&s.exterior) + bytes(&s.holes) + s.holes.iter().map(bytes).sum::<usize>())
            .sum::<usize>()
}

type Ledger = HashMap<usize, usize>;

fn shared<T>(ledger: &mut Ledger, data: &Arc<T>, extra: impl FnOnce(&T) -> usize) {
    ledger.entry(Arc::as_ptr(data) as usize).or_insert_with(|| size_of::<T>() + extra(data));
}

fn source_mesh_bytes(mesh: &TriMesh3D) -> (usize, Ledger) {
    let mut ledger = Ledger::new();
    shared(&mut ledger, &mesh.geometry, |g| {
        bytes(&g.vertices)
            + bytes(&g.indices)
            + bytes(&g.surfaces)
            + g.grid_edges.as_ref().map_or(0, bytes)
            + g.face_sources.as_ref().map_or(0, bytes)
            + g.topology.estimated_bytes()
            + g.edges.as_ref().map_or(0, |edges| edges.estimated_bytes())
    });
    for surface in &mesh.surfaces {
        shared(&mut ledger, surface, |s| s.chart.as_ref().map_or(0, |c| bytes(&c.clip_planes)));
        shared(&mut ledger, &surface.geometry, |g| g.owned_bytes());
        if let mathdraw_core::SurfaceGeometry::SampledGrid(grid) = surface.geometry.as_ref() {
            shared(&mut ledger, grid, |g| g.estimated_bytes());
        }
    }
    (size_of::<TriMesh3D>() + mesh.vertex_colors.as_ref().map_or(0, bytes), ledger)
}

fn raster_bytes(r: &mathdraw_core::ProjectedRaster2D, ledger: &mut Ledger) -> usize {
    ledger.insert(r.rgb.as_ptr() as usize, r.rgb.len());
    ledger.insert(r.alpha.as_ptr() as usize, r.alpha.len());
    bytes(&r.clip_rings) + r.clip_rings.iter().map(bytes).sum::<usize>()
}

fn limits_bytes(limits: &mathdraw_core::StrokeLimits, ledger: &mut Ledger) {
    if limits.contacts.is_empty() {
        return;
    }
    shared(ledger, &limits.contacts, bytes);
    for (_, boundary) in limits.contacts.iter() {
        shared(ledger, boundary, |b| b.heap_bytes());
    }
}

fn path_bytes(p: &mathdraw_core::Path2DItem) -> usize {
    bytes(&p.cmds) + p.stroke.as_ref().map_or(0, |s| bytes(&s.dash_pt))
}

fn mesh_bytes(m: &mathdraw_core::scene::ProjectedMesh2D) -> usize {
    let clips = m.front_clip_contours.iter().chain(&m.back_clip_contours);
    m.material.mesh_edge.as_ref().map_or(0, |e| bytes(&e.style().dash_pt))
        + bytes(&m.front_tris)
        + bytes(&m.back_tris)
        + bytes(&m.front_mesh_edges)
        + bytes(&m.back_mesh_edges)
        + bytes(&m.front_clip_contours)
        + bytes(&m.back_clip_contours)
        + clips.map(|c| bytes(&c.points)).sum::<usize>()
}

fn curve_bytes(c: &mathdraw_core::ProjectedCurve2D) -> usize {
    bytes(&c.visible_stroke.dash_pt)
        + bytes(&c.segments)
        + bytes(&c.visible_clip)
        + c.visible_clip.iter().map(|r| bytes(&r.points)).sum::<usize>()
        + c.segments.iter().map(|s| bytes(&s.points) + s.colors.as_ref().map_or(0, bytes)).sum::<usize>()
}

fn paint_bytes(items: &Vec<mathdraw_core::Paint>, ledger: &mut Ledger) -> usize {
    use mathdraw_core::Ink;
    let mut own = bytes(items);
    for item in items {
        own += bytes(&item.source.child) + bytes(&item.source.derived);
        if let Some(t) = &item.trace {
            shared(ledger, t, |_| 0);
            limits_bytes(&t.limits, ledger);
        }
        if let Ink::Edges(sheet) = &item.ink {
            for e in sheet.edges() {
                limits_bytes(&e.trace.limits, ledger);
            }
        }
        match &item.ink {
            Ink::Group(g) => {
                if let Some(clip) = &g.clip {
                    shared(ledger, clip, bytes);
                }
                own += paint_bytes(&g.items, ledger);
            }
            Ink::Surface(s) | Ink::Edges(s) => {
                shared(ledger, &s.mesh, mesh_bytes);
                shared(ledger, &s.mesh.surface_ids, bytes);
            }
            Ink::Curve(c) => {
                shared(ledger, c, curve_bytes);
                limits_bytes(&c.limits, ledger);
            }
            Ink::Outline(o) => {
                for guard in &o.limits {
                    limits_bytes(guard, ledger);
                }
                shared(ledger, o, |o| o.paths.heap_bytes() + bytes(&o.stroke.dash_pt) + bytes(&o.limits));
            }
            Ink::Polys(ps) => shared(ledger, ps, |v| {
                bytes(v)
                    + v.iter()
                        .map(|p| bytes(&p.tris) + bytes(&p.contours) + p.contours.iter().map(bytes).sum::<usize>())
                        .sum::<usize>()
            }),
            Ink::Raster(r) => {
                let len = raster_bytes(r, ledger);
                shared(ledger, r, |_| len);
            }
            Ink::Path(p) => shared(ledger, p, path_bytes),
            Ink::Bands(bs) => shared(ledger, bs, |v| bytes(v) + v.iter().map(|b| path_bytes(&b.path)).sum::<usize>()),
            Ink::Triangles(tris) => shared(ledger, tris, bytes),
            Ink::Stamp(s) => {
                let extra = match &s.content {
                    StampContent::Vector(v) => shapes_bytes(v),
                    StampContent::Text(t) => {
                        shared_run(&t.run, ledger);
                        0
                    }
                    StampContent::Raster(r) => size_of_val(&**r) + raster_bytes(r, ledger),
                };
                shared(ledger, s, |_| extra);
            }
        }
    }
    own
}

fn panel_bytes(panel: &RenderedScene2D) -> (usize, Ledger) {
    let mut ledger = Ledger::new();
    let mut own = size_of_val(panel) + bytes(&panel.layers);
    for layer in &panel.layers {
        own += bytes(&layer.stack) + paint_bytes(&layer.surround, &mut ledger) + paint_bytes(&layer.paint, &mut ledger);
    }
    (own, ledger)
}

fn shared_run(run: &Arc<GlyphRun>, shared: &mut Ledger) {
    let font = &run.font;
    let key = Arc::as_ptr(run) as usize;
    let alloc = size_of::<GlyphRun>() + bytes(&run.items) + run.text.as_ref().map_or(0, String::capacity);
    shared.insert(key, alloc);
    shared.insert(Arc::as_ptr(font) as usize, size_of::<FontInstance>() + bytes(&font.key().axes));
    shared.insert(font.bytes().as_ptr() as usize, font.bytes().len());
}

impl DaemonCache {
    pub fn font(&mut self, spec: &FontSpec) -> Result<Arc<FontInstance>, EngineError> {
        let previous = self.recent_file.upgrade();
        let font = FontInstance::load_reusing(spec, previous.as_deref())?;
        let shared = self.intern_font(font);
        if spec.path.is_some() {
            self.recent_file = Arc::downgrade(&shared);
        }
        Ok(shared)
    }

    fn intern_font(&mut self, font: FontInstance) -> Arc<FontInstance> {
        let id = font.key().fingerprint();
        if let Some(existing) = self.font_pool.get(&id).and_then(Weak::upgrade) {
            return existing;
        }
        self.font_pool.retain(|_, weak| weak.strong_count() > 0);
        let shared = self.font_pool.values().filter_map(Weak::upgrade).find(|f| f.key().digest == font.key().digest);
        let font = Arc::new(font.share_bytes(shared.as_deref()));
        self.font_pool.insert(id, Arc::downgrade(&font));
        font
    }

    pub fn run(&self, h: GeomHandle) -> Result<Arc<GlyphRun>, EngineError> {
        match self.entries.get(&h) {
            Some(CachedPayload::Run(r)) => Ok(r.clone()),
            _ => Err(EngineError::new("INVALID_HANDLE", "expected live GlyphRun")),
        }
    }

    fn insert_budgeted(
        &mut self,
        payload: CachedPayload,
        own: usize,
        shared: Ledger,
        hash: u64,
        pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        // Evicting the last older owner may change the incremental cost.
        loop {
            let extra =
                shared.iter().filter(|(k, _)| !self.shared_ledger.contains_key(*k)).map(|(_, b)| *b).sum::<usize>();
            let need = own.saturating_add(extra);
            if self.total_bytes().saturating_add(need) <= self.config.max_bytes {
                break;
            }
            self.reserve(need)?;
        }
        Ok(self.insert_payload_with_shared(payload, own, shared, hash, pins))
    }

    pub fn insert_run(
        &mut self,
        run: Arc<GlyphRun>,
        hash: u64,
        pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        let mut shared = HashMap::new();
        shared_run(&run, &mut shared);
        self.insert_budgeted(CachedPayload::Run(run), size_of::<CachedPayload>(), shared, hash, pins)
    }

    pub fn insert_text_asset(
        &mut self,
        run: &Arc<GlyphRun>,
        color: mathdraw_core::ColorRgba,
        hash: u64,
        pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        let mut shared = HashMap::new();
        shared_run(run, &mut shared);
        self.insert_budgeted(CachedPayload::Asset2D(run.asset(color)), size_of::<CachedPayload>(), shared, hash, pins)
    }

    pub fn new(config: DaemonCacheConfig) -> Self {
        Self {
            config,
            next_handle: 1,
            tick: 0,
            own_bytes_total: 0,
            shared_bytes_total: 0,
            font_pool: HashMap::new(),
            recent_file: Weak::new(),
            shared_ledger: HashMap::new(),
            entries: HashMap::new(),
            meta: HashMap::new(),
            handle_hashes: HashMap::new(),
            op_index: HashMap::new(),
        }
    }

    pub(crate) fn profile_residency(&self, root: usize, local: usize) {
        eprintln!(
            "profile entries={} own_bytes={} shared_bytes={} root_pins={root} local_pins={local}",
            self.entries.len(),
            self.own_bytes_total,
            self.shared_bytes_total
        );
    }

    pub fn total_bytes(&self) -> usize {
        self.own_bytes_total.saturating_add(self.shared_bytes_total)
    }

    #[cfg(test)]
    pub fn own_bytes(&self) -> usize {
        self.own_bytes_total
    }

    #[cfg(test)]
    pub fn shared_bytes(&self) -> usize {
        self.shared_bytes_total
    }

    #[cfg(test)]
    pub fn pinned_over_budget_bytes(&self) -> usize {
        self.total_bytes().saturating_sub(self.config.max_bytes)
    }

    pub fn content_hash_of(&self, handle: GeomHandle) -> Option<u64> {
        self.handle_hashes.get(&handle).copied()
    }

    pub fn get_mesh(&mut self, handle: GeomHandle) -> Option<&TriMesh3D> {
        self.touch(handle);
        self.peek_mesh(handle)
    }

    pub fn mesh_arc(&self, h: GeomHandle) -> Option<std::sync::Arc<TriMesh3D>> {
        match self.entries.get(&h)? {
            CachedPayload::Mesh(m) => Some(m.clone()),
            _ => None,
        }
    }
    pub fn peek_mesh(&self, handle: GeomHandle) -> Option<&TriMesh3D> {
        match self.entries.get(&handle) {
            Some(CachedPayload::Mesh(m)) => Some(m),
            _ => None,
        }
    }

    pub fn get_wrapped_asset(&mut self, handle: GeomHandle) -> Option<&std::sync::Arc<mathdraw_core::Decal>> {
        self.touch(handle);
        match self.entries.get(&handle) {
            Some(CachedPayload::WrappedAsset(a)) => Some(a),
            _ => None,
        }
    }

    pub fn get_asset(&mut self, handle: GeomHandle) -> Option<&Asset2D> {
        self.touch(handle);
        self.asset_ref(handle)
    }

    pub fn asset_ref(&self, handle: GeomHandle) -> Option<&Asset2D> {
        match self.entries.get(&handle) {
            Some(CachedPayload::Asset2D(a)) => Some(a),
            _ => None,
        }
    }

    pub fn get_pdf_doc(&mut self, handle: GeomHandle) -> Option<&PdfDocData> {
        self.touch(handle);
        match self.entries.get(&handle) {
            Some(CachedPayload::PdfDoc(d)) => Some(d),
            _ => None,
        }
    }

    #[cfg(test)]
    pub fn get_panel(&self, handle: GeomHandle) -> Option<&RenderedScene2D> {
        match self.entries.get(&handle) {
            Some(CachedPayload::RenderedPanel(p) | CachedPayload::ScopedPanel(p)) => Some(p.as_ref()),
            _ => None,
        }
    }

    pub fn panel_arc(&self, handle: GeomHandle) -> Option<Arc<RenderedScene2D>> {
        match self.entries.get(&handle) {
            Some(CachedPayload::RenderedPanel(p) | CachedPayload::ScopedPanel(p)) => Some(Arc::clone(p)),
            _ => None,
        }
    }

    pub fn get_region2(&mut self, handle: GeomHandle) -> Option<&Region2Data> {
        self.touch(handle);
        self.peek_region2(handle)
    }

    pub fn peek_region2(&self, handle: GeomHandle) -> Option<&Region2Data> {
        match self.entries.get(&handle) {
            Some(CachedPayload::Region2(r)) => Some(r),
            _ => None,
        }
    }

    pub fn get_curve_branches(&mut self, handle: GeomHandle) -> Option<&CachedCurveBranches> {
        self.touch(handle);
        match self.entries.get(&handle) {
            Some(CachedPayload::CurveBranches(b)) => Some(b),
            _ => None,
        }
    }

    pub(crate) fn touch(&mut self, handle: GeomHandle) {
        self.tick += 1;
        if let Some(m) = self.meta.get_mut(&handle) {
            m.last_used_tick = self.tick;
        }
    }

    /// Looks up an operator cache key, ensuring all referenced handles still exist.
    pub fn lookup_op(&mut self, key: &OpCacheKey, session_pins: &mut HashSet<GeomHandle>) -> Option<Vec<GeomHandle>> {
        let handles = self.op_index.get(key)?.clone();
        if !handles.iter().all(|h| self.entries.contains_key(h)) {
            self.op_index.remove(key);
            return None;
        }
        for &h in &handles {
            self.pin_handle(h, session_pins);
        }
        if std::env::var_os("MATHDRAW_PROFILE").is_some() {
            eprintln!("profile cache_hits=1");
        }
        Some(handles)
    }

    pub fn insert_op_result(&mut self, key: OpCacheKey, handles: Vec<GeomHandle>) {
        if key.params_hash >> 63 == 0 && key.input_hashes.iter().all(|h| h >> 63 == 0) {
            self.op_index.insert(key, handles);
        }
    }

    pub fn insert_mesh(
        &mut self,
        mesh: TriMesh3D,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let (own_bytes, shared) = source_mesh_bytes(&mesh);
        self.insert_payload_with_shared(
            CachedPayload::Mesh(Arc::new(mesh)),
            own_bytes,
            shared,
            content_hash,
            session_pins,
        )
    }

    pub fn insert_wrapped_asset(
        &mut self,
        wa: mathdraw_core::Decal,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let bytes = estimate_wrapped_asset_bytes(&wa.asset) + bytes(&wa.planes);
        self.insert_payload(CachedPayload::WrappedAsset(wa.into()), bytes, content_hash, session_pins)
    }

    pub fn insert_asset(
        &mut self,
        asset: Asset2D,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let bytes = estimate_asset_bytes(&asset);
        self.insert_payload(CachedPayload::Asset2D(asset), bytes, content_hash, session_pins)
    }

    pub fn insert_pdf_doc(
        &mut self,
        doc: PdfDocData,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let bytes = doc.bytes.len().max(256);
        self.insert_payload(CachedPayload::PdfDoc(doc), bytes, content_hash, session_pins)
    }

    pub fn insert_panel(
        &mut self,
        panel: RenderedScene2D,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        let (bytes, shared) = panel_bytes(&panel);
        self.insert_budgeted(CachedPayload::RenderedPanel(Arc::new(panel)), bytes, shared, content_hash, session_pins)
    }

    pub fn insert_region2(
        &mut self,
        region: Region2Data,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let bytes = estimate_region2_bytes(&region);
        self.insert_payload(CachedPayload::Region2(region), bytes, content_hash, session_pins)
    }

    pub fn insert_curve_branches(
        &mut self,
        res: CachedCurveBranches,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let bytes = estimate_branches_bytes(&res);
        self.insert_payload(CachedPayload::CurveBranches(res), bytes, content_hash, session_pins)
    }

    pub(crate) fn fresh_id(&mut self) -> GeomHandle {
        let handle = GeomHandle(self.next_handle);
        self.next_handle += 1;
        handle
    }

    fn reserve(&mut self, bytes: usize) -> Result<(), EngineError> {
        self.evict_to(self.config.max_bytes.saturating_sub(bytes));
        if self.total_bytes().saturating_add(bytes) > self.config.max_bytes {
            return Err(EngineError::new(
                "CACHE_BUDGET_EXCEEDED",
                format!(
                    "cache budget {} bytes, retained {} bytes, additional {} bytes required",
                    self.config.max_bytes,
                    self.total_bytes(),
                    bytes
                ),
            ));
        }
        Ok(())
    }

    pub(crate) fn insert_prepared(
        &mut self,
        mut scene: PreparedScene,
        bytes: usize,
        pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        if let Err(error) = self.reserve(bytes) {
            self.unpin_session(&mut scene.dependencies);
            return Err(error);
        }
        Ok(self.insert_payload(CachedPayload::Prepared(scene.into()), bytes, 0, pins))
    }

    pub(crate) fn prepared(&self, h: GeomHandle) -> Option<std::sync::Arc<PreparedScene>> {
        if let Some(CachedPayload::Prepared(scene)) = self.entries.get(&h) {
            Some(scene.clone())
        } else {
            None
        }
    }

    pub(crate) fn insert_scoped_panel(
        &mut self,
        panel: Arc<RenderedScene2D>,
        hash: u64,
        pins: &mut HashSet<GeomHandle>,
    ) -> Result<GeomHandle, EngineError> {
        let (bytes, shared) = panel_bytes(&panel);
        self.insert_budgeted(CachedPayload::ScopedPanel(panel), bytes, shared, hash, pins)
    }

    fn insert_payload(
        &mut self,
        payload: CachedPayload,
        own_bytes: usize,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        self.insert_payload_with_shared(payload, own_bytes, Ledger::new(), content_hash, session_pins)
    }

    fn insert_payload_with_shared(
        &mut self,
        payload: CachedPayload,
        own_bytes: usize,
        shared_allocs: Ledger,
        content_hash: u64,
        session_pins: &mut HashSet<GeomHandle>,
    ) -> GeomHandle {
        let handle = self.fresh_id();
        self.tick += 1;

        let mut shared_keys = Vec::with_capacity(shared_allocs.len());
        for (key, bytes) in shared_allocs {
            shared_keys.push(key);
            let entry = self.shared_ledger.entry(key).or_insert_with(|| {
                self.shared_bytes_total = self.shared_bytes_total.saturating_add(bytes);
                SharedResourceEntry { bytes, ref_count: 0 }
            });
            entry.ref_count += 1;
        }

        self.entries.insert(handle, payload);
        self.handle_hashes.insert(handle, content_hash);
        self.meta
            .insert(handle, CacheEntryMeta { handle, own_bytes, shared_keys, pin_count: 0, last_used_tick: self.tick });
        self.own_bytes_total = self.own_bytes_total.saturating_add(own_bytes);
        self.pin_handle(handle, session_pins);
        self.evict_lru_if_needed();
        handle
    }

    pub fn pin_handle(&mut self, handle: GeomHandle, session_pins: &mut HashSet<GeomHandle>) {
        self.touch(handle);
        if session_pins.insert(handle) {
            if let Some(m) = self.meta.get_mut(&handle) {
                m.pin_count = m.pin_count.saturating_add(1);
            }
        }
    }

    /// Unpins every handle owned by the ending session or lexical scope and triggers LRU eviction.
    pub fn unpin_session(&mut self, session_pins: &mut HashSet<GeomHandle>) {
        self.release_pins(session_pins.drain());
        self.evict_lru_if_needed();
    }

    fn release_pins(&mut self, handles: impl IntoIterator<Item = GeomHandle>) {
        for handle in handles {
            let Some(meta) = self.meta.get_mut(&handle) else { continue };
            meta.pin_count = meta.pin_count.saturating_sub(1);
            let transient =
                matches!(self.entries.get(&handle), Some(CachedPayload::Prepared(_) | CachedPayload::ScopedPanel(_)));
            if meta.pin_count == 0 && transient {
                self.remove_handle(handle);
            }
        }
    }

    fn evict_lru_if_needed(&mut self) {
        self.evict_to(self.config.max_bytes);
    }

    fn evict_to(&mut self, limit: usize) {
        if self.total_bytes() <= limit {
            return;
        }
        let mut candidates: Vec<(u64, GeomHandle)> =
            self.meta.values().filter(|m| m.pin_count == 0).map(|m| (m.last_used_tick, m.handle)).collect();
        candidates.sort_by_key(|&(tick, _)| tick);

        for (_, handle) in candidates {
            if self.total_bytes() <= limit {
                break;
            }
            self.remove_handle(handle);
        }
        self.op_index.retain(|_, hs| hs.iter().all(|h| self.entries.contains_key(h)));
    }

    fn release_shared_key(&mut self, key: usize) {
        let Some(entry) = self.shared_ledger.get_mut(&key) else { return };
        entry.ref_count = entry.ref_count.saturating_sub(1);
        if entry.ref_count == 0 {
            let released = entry.bytes;
            self.shared_ledger.remove(&key);
            self.shared_bytes_total = self.shared_bytes_total.saturating_sub(released);
        }
    }

    fn remove_handle(&mut self, handle: GeomHandle) {
        // Release ledger references BEFORE dropping the payload so Arc addresses remain live during lookup.
        if let Some(m) = self.meta.remove(&handle) {
            self.own_bytes_total = self.own_bytes_total.saturating_sub(m.own_bytes);
            for key in m.shared_keys {
                self.release_shared_key(key);
            }
        }
        if let Some(CachedPayload::Prepared(scene)) = self.entries.remove(&handle) {
            self.release_pins(scene.dependencies.iter().copied());
        }
        self.handle_hashes.remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grid(cells: usize) -> TriMesh3D {
        let n = cells + 1;
        TriMesh3D::from_param_grid(mathdraw_core::ParamSurfaceGrid {
            u_count: n,
            v_count: n,
            u_range: (0., 1.),
            v_range: (0., 1.),
            points: (0..n * n).map(|i| [(i % n) as f64, (i / n) as f64, 0.]).collect(),
            normals: vec![[0., 0., 1.]; n * n],
            u_periodic: false,
            v_periodic: false,
        })
    }

    #[test]
    fn pinned_grid_and_its_gouraud_panel_fit_the_per_cell_cache_budget() {
        use mathdraw_core::{CameraSpec, ColorRgba, MaterialSpec, Scene3D, SceneMesh, ShadingMode, TransparencyMode};

        // Same live objects and budget per cell as the 800 x 800 stress grid.
        let cells = 64;
        let max_bytes = DaemonCacheConfig::default().max_bytes / 800 * cells / 800 * cells;
        let mut cache = DaemonCache::new(DaemonCacheConfig { max_bytes });
        let mut pins = HashSet::new();
        let raw = cache.insert_mesh(grid(cells), 1, &mut pins);
        let plain = cache.peek_mesh(raw).unwrap();
        let colors = plain.vertices.iter().map(|v| [v.uv.x as f32, v.uv.y as f32, 0.]).collect();
        let colored = cache.insert_mesh(plain.with_vertex_colors(colors), 2, &mut pins);
        let target = glam::DVec3::new(cells as f64 / 2., cells as f64 / 2., 0.);
        let scene = Scene3D {
            meshes: vec![SceneMesh {
                mesh: cache.peek_mesh(colored).unwrap().clone(),
                material: MaterialSpec {
                    base_color: ColorRgba::rgb(1., 1., 1.),
                    back_color: None,
                    specular: 0.,
                    shininess: 32.,
                    crease_angle_deg: 35.,
                    cel_bands: None,
                    mesh_edge: None,
                    transparency: TransparencyMode::PerFacet,
                    shading: ShadingMode::Gouraud,
                },
                silhouette_stroke: None,
                hidden_silhouette_stroke: None,
            }],
            curves: vec![],
            decals: vec![],
            labels: vec![],
            markers_3d: vec![],
            overlays_2d: vec![],
            camera: CameraSpec::orthographic(target + 10. * glam::DVec3::Z, target, cells as f64 / 2.),
            lighting: Default::default(),
            tuning: Default::default(),
        };
        let panel = scene.render_2d((300., 300.)).unwrap();
        let cost = panel_bytes(&panel);
        assert!(cost.1.values().sum::<usize>() >= 2 * cells * cells * size_of::<mathdraw_core::ProjectedTri2D>());
        let output = cache.insert_panel(panel.clone(), 3, &mut pins).unwrap();
        assert!(cache.total_bytes() <= max_bytes);
        assert!(cache.peek_mesh(raw).unwrap().vertex_colors.is_none());
        assert!(cache.peek_mesh(colored).unwrap().vertex_colors.is_some());
        assert!(cache.get_panel(output).is_some());
        cache.config.max_bytes = cache.total_bytes() + cost.0 - 1;
        let error = cache.insert_panel(panel, 4, &mut pins).unwrap_err();
        assert_eq!(error.code, "CACHE_BUDGET_EXCEEDED");
        assert_eq!(pins.len(), 3);
    }

    #[test]
    fn recoloring_shares_the_grid_and_charges_only_owned_colors() {
        let mut cache = DaemonCache::new(DaemonCacheConfig { max_bytes: 0 });
        let (mut first, mut second) = (HashSet::new(), HashSet::new());
        let source = cache.insert_mesh(grid(16), 1, &mut first);
        let before = cache.total_bytes();
        let mesh = cache.peek_mesh(source).unwrap();
        let colors = vec![[1., 0., 0.]; mesh.vertices.len()];
        let color_bytes = bytes(&colors);
        let colored = cache.insert_mesh(mesh.with_vertex_colors(colors), 2, &mut second);
        assert_eq!(cache.total_bytes() - before, size_of::<TriMesh3D>() + color_bytes);
        let original = cache.peek_mesh(source).unwrap();
        let variant = cache.peek_mesh(colored).unwrap();
        assert!(Arc::ptr_eq(&original.geometry, &variant.geometry));
        let scalars = vec![0.5; original.vertices.len()];
        let mapped = variant.with_scalar_colormap(&scalars, mathdraw_core::Colormap::Viridis);
        assert!(Arc::ptr_eq(&mapped.geometry, &original.geometry));
        assert_ne!(mapped.vertex_colors, variant.vertex_colors);
        let mut changed = variant.clone();
        changed.vertices[0].pos.x += 1.;
        assert_ne!(changed.vertices[0].pos, original.vertices[0].pos);
        assert_eq!(variant.vertices[0].pos, original.vertices[0].pos);
        cache.unpin_session(&mut first);
        assert_eq!(cache.total_bytes(), before + color_bytes);
        cache.unpin_session(&mut second);
        assert_eq!(cache.total_bytes(), 0);
    }

    #[test]
    fn mesh_accounting_uses_buffer_capacity_without_a_transient_bvh() {
        let mut mesh = TriMesh3D::new();
        mesh.vertices.reserve_exact(50);
        mesh.indices.reserve_exact(90);
        let source = grid(4);
        mesh.vertices.extend_from_slice(&source.vertices);
        mesh.indices.extend_from_slice(&source.indices);
        let extra = bytes(&mesh.vertices) + bytes(&mesh.indices);
        let mut cache = DaemonCache::new(Default::default());
        let mut pins = HashSet::new();
        cache.insert_mesh(TriMesh3D::new(), 1, &mut pins);
        let empty = cache.total_bytes();
        cache.insert_mesh(mesh, 2, &mut pins);
        assert_eq!(cache.total_bytes(), 2 * empty + extra);
    }

    #[test]
    fn eviction_invalidates_partial_results_but_keeps_live_hits() {
        let mut cache = DaemonCache::new(DaemonCacheConfig { max_bytes: 400 });
        let mut pins = HashSet::new();
        let mut held = HashSet::new();
        let key = |params_hash| OpCacheKey { op_name: "test", input_hashes: vec![], params_hash };
        let handles: Vec<_> = (0..5).map(|i| cache.insert_mesh(TriMesh3D::new(), i, &mut pins)).collect();
        cache.insert_op_result(key(1), handles.clone());
        cache.insert_op_result(key(2), vec![handles[0]]);
        assert_eq!(cache.lookup_op(&key(2), &mut held), Some(vec![handles[0]]));
        cache.unpin_session(&mut pins);
        assert!(!cache.op_index.contains_key(&key(1)));
        assert_eq!(cache.lookup_op(&key(2), &mut held), Some(vec![handles[0]]));
        assert!(cache.total_bytes() <= 400);
    }

    #[test]
    fn session_pinning_blocks_eviction_until_end_session() {
        let mut cache = DaemonCache::new(DaemonCacheConfig { max_bytes: 400 });
        let mut pins = HashSet::new();

        let h1 = cache.insert_mesh(TriMesh3D::new(), 11, &mut pins);
        let h2 = cache.insert_mesh(TriMesh3D::new(), 22, &mut pins);
        assert!(cache.get_mesh(h1).is_some());
        assert!(cache.get_mesh(h2).is_some());

        cache.unpin_session(&mut pins);
        assert!(cache.total_bytes() <= 400);
        assert!(cache.get_mesh(h1).is_none());
        assert!(cache.get_mesh(h2).is_some());
    }

    #[test]
    fn shared_surface_counted_once_across_entries_and_freed_on_last_eviction() {
        use mathdraw_core::{ParamSurfaceGrid, SphereSpec};
        let mut cache = DaemonCache::new(DaemonCacheConfig { max_bytes: 0 });
        let mut pins_a = HashSet::new();
        let mut pins_b = HashSet::new();

        // Build a parametric grid mesh with a non-trivial shared GridSurface.
        let mut pts = Vec::new();
        for iu in 0..=24 {
            let u = iu as f64 / 24.0;
            for iv in 0..=24 {
                let v = iv as f64 / 24.0;
                pts.push([u, v, 0.2 * (u * 3.0).sin() * (v * 3.0).cos()]);
            }
        }
        let m1 = TriMesh3D::from_param_grid(ParamSurfaceGrid {
            points: pts,
            normals: vec![[0.0, 0.0, 1.0]; 25 * 25],
            u_count: 25,
            v_count: 25,
            u_range: (0.0, 1.0),
            v_range: (0.0, 1.0),
            u_periodic: false,
            v_periodic: false,
        });
        let m2 = m1.clone();
        let h1 = cache.insert_mesh(m1, 101, &mut pins_a);
        let shared_after_one = cache.shared_bytes();
        assert!(shared_after_one > 1024, "expected non-trivial shared GridSurface bytes");
        assert!(cache.pinned_over_budget_bytes() > 0);

        // Second entry sharing the exact same Arc<SurfaceInstance> / Arc<GridSurface> must NOT double-count shared bytes!
        let h2 = cache.insert_mesh(m2, 102, &mut pins_b);
        assert_eq!(cache.shared_bytes(), shared_after_one, "shared resource must not be double-counted");

        // Trigger lazy UV index build via inverse_uv on h1, which was already budgeted at insertion.
        let chart = cache.peek_mesh(h1).unwrap().primary_chart().unwrap();
        let point = chart.eval_uv(0.5, 0.5).unwrap().0;
        assert!(chart.inverse_uv(point).is_some());

        let mathdraw_core::SurfaceGeometry::SampledGrid(grid) = chart.geometry.as_ref() else {
            panic!("expected sampled grid");
        };
        let reserved = &cache.shared_ledger[&(Arc::as_ptr(grid) as usize)];
        assert_eq!(reserved.ref_count, 2);
        assert!(reserved.bytes > bytes(&grid.points) + bytes(&grid.normals));
        let shared_after_lazy = cache.shared_bytes();
        assert_eq!(shared_after_lazy, shared_after_one);

        // Unpinning first session evicts h1 (max_bytes = 0), but h2 still holds the shared GridSurface!
        cache.unpin_session(&mut pins_a);
        assert!(cache.peek_mesh(h1).is_none());
        assert!(cache.peek_mesh(h2).is_some());
        assert_eq!(cache.shared_bytes(), shared_after_lazy, "shared bytes must persist while h2 is live");

        // Unpinning second session evicts h2 and brings ledger cleanly back to zero baseline.
        cache.unpin_session(&mut pins_b);
        assert_eq!(cache.own_bytes(), 0);
        assert_eq!(cache.shared_bytes(), 0);
        assert_eq!(cache.total_bytes(), 0);

        // Sanity: unrelated sphere mesh also returns cleanly to zero after unpin.
        let _ = cache.insert_mesh(
            TriMesh3D::sphere(SphereSpec { center: glam::DVec3::ZERO, radius: 1.0, u_segs: 12, v_segs: 8 }),
            200,
            &mut pins_a,
        );
        cache.unpin_session(&mut pins_a);
        assert_eq!(cache.total_bytes(), 0);
    }
}

#[test]
fn failed_serialization_bypasses_operator_cache() {
    struct Bad;
    impl serde::Serialize for Bad {
        fn serialize<S: serde::Serializer>(&self, _: S) -> Result<S::Ok, S::Error> {
            Err(serde::ser::Error::custom("invalid"))
        }
    }
    let key = OpCacheKey { op_name: "fixture", input_hashes: vec![], params_hash: hash_serde(&Bad) };
    let mut cache = DaemonCache::new(DaemonCacheConfig::default());
    cache.insert_op_result(key.clone(), vec![]);
    assert_ne!(key.params_hash, hash_serde(&Bad));
    assert!(cache.lookup_op(&key, &mut HashSet::new()).is_none());
}
