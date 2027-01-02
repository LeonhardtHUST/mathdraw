use crate::protocol::*;
use mathdraw_core::{GeomHandle, GeomInput};

type Map<'a> = dyn FnMut(&mut GeomHandle) -> Result<(), EngineError> + 'a;

fn mesh(input: &mut GeomInput, map: &mut Map<'_>) -> Result<(), EngineError> {
    if let GeomInput::Handle(handle) = input {
        map(handle)?;
    }
    Ok(())
}

fn overlay(layer: &mut Overlay2DLayerRef, map: &mut Map<'_>) -> Result<(), EngineError> {
    for node in &mut layer.nodes {
        match node {
            OverlayNodeRef::Path { .. } => {}
            OverlayNodeRef::Stamp { stamp } => map(&mut stamp.asset)?,
            OverlayNodeRef::Group { layer: child } => overlay(child, map)?,
        }
    }
    Ok(())
}

fn curve(curve: &mut Curve3DRef, map: &mut Map<'_>) -> Result<(), EngineError> {
    for marker in &mut curve.markers {
        if let MarkerKindRef::ScreenAsset { asset, .. } = &mut marker.kind {
            map(asset)?;
        }
    }
    Ok(())
}

fn scene(scene: &mut Scene3DRef, map: &mut Map<'_>) -> Result<(), EngineError> {
    scene.meshes.iter_mut().try_for_each(|n| mesh(&mut n.target, map))?;
    scene.curves.iter_mut().try_for_each(|c| curve(c, map))?;
    scene.decals.iter_mut().try_for_each(&mut *map)?;
    scene.labels.iter_mut().try_for_each(|l| map(&mut l.asset))?;
    scene.markers_3d.iter_mut().try_for_each(|m| map(&mut m.asset))?;
    scene.overlays_2d.iter_mut().try_for_each(|l| overlay(l, map))
}

// Both handle translation and publication visit panel *occurrences* in
// layout order. Repeated handles are independent positions.
pub(super) fn panels(
    node: &mut Diagram2DRef,
    path: &mut Vec<usize>,
    visit: &mut impl FnMut(&[usize], (f64, f64), &mut GeomHandle) -> Result<(), EngineError>,
) -> Result<(), EngineError> {
    use Diagram2DRef::*;
    match node {
        Panel { id, width_pt, height_pt } => {
            let mut handle = GeomHandle(*id);
            visit(path, (*width_pt, *height_pt), &mut handle)?;
            *id = handle.0;
        }
        HCat { items } | VCat { items } => {
            for (i, child) in items.iter_mut().enumerate() {
                path.push(i);
                panels(child, path, visit)?;
                path.pop();
            }
        }
        StrutX { width_pt: x } | StrutY { height_pt: x } => {
            if !x.is_finite() {
                return Err(EngineError::new("INVALID_PANEL", "nonfinite strut"));
            }
        }
    }
    Ok(())
}

fn diagram(d: &mut Diagram2DRef, map: &mut Map<'_>) -> Result<(), EngineError> {
    panels(d, &mut vec![], &mut |_, _, id| map(id))
}

fn unwrap(
    host: &mut GeomInput,
    items: &mut [UVItemRef],
    view: Option<&mut UVViewRef>,
    map: &mut Map<'_>,
) -> Result<(), EngineError> {
    mesh(host, map)?;
    for item in items {
        match item {
            UVItemRef::Curve { curve: c } => curve(c, map)?,
            UVItemRef::Decal { decal } => map(decal)?,
        }
    }
    if let Some(view) = view {
        scene(&mut view.scene, map)?;
    }
    Ok(())
}

pub(crate) fn request(req: &mut RpcRequest, map: &mut Map<'_>) -> Result<(), EngineError> {
    use RpcRequest::*;
    match req {
        TransformMesh { target, .. }
        | ProjectMesh { target, .. }
        | IntersectCurveSurface { target, .. }
        | BuildInstancedMesh { target, .. }
        | SetVertexColors { target, .. }
        | UpdateMeshVertices { target, .. }
        | MeshSignedDistance3D { target, .. }
        | BoundingBox { target } => mesh(target, map),
        Split { target, cutter, .. } => {
            mesh(target, map)?;
            if let RpcCutter::Mesh { cutter } = cutter {
                mesh(cutter, map)?;
            }
            Ok(())
        }
        BoolOp { a, b, .. } => {
            mesh(a, map)?;
            mesh(b, map)
        }
        UnwrapItems { host, items, view, .. } => unwrap(host, items, view.as_deref_mut(), map),
        WrapWith { host, source, .. } => {
            mesh(host, map)?;
            match source {
                WrapSource::Asset { asset } => map(asset),
                WrapSource::Region { region, .. } => map(region),
                WrapSource::Polygon { .. } => Ok(()),
            }
        }
        GetGlyphRunItems { run } | GetRunOutlines { run } | BuildGlyphRunAsset { run, .. } => map(run),
        ExtractPdfPage { doc, .. } => map(doc),
        RegionFromAsset { asset, .. } => map(asset),
        RegionBool { a, b, .. } => {
            map(a)?;
            map(b)
        }
        RegionComponents { region }
        | RegionSign { region, .. }
        | RegionSignedDistance { region, .. }
        | RegisterRegion(crate::protocol::RegisterRegionReq { region })
        | RegisterExtrude(crate::protocol::RegisterExtrudeReq { region, .. }) => map(region),
        MeasureScene { scene: s, .. }
        | RenderWith { scene: s, .. }
        | ExportGlb { scene: s, .. }
        | PrepareScene { scene: s } => scene(s, map),
        RenderPreparedFrame { prepared, .. } | MeasurePreparedFrame { prepared, .. } => map(prepared),
        ExportPdf { diagram: d, .. } | ExportSvg { diagram: d, .. } | PushAnimFrame { diagram: d, .. } => {
            diagram(d, map)
        }
        Render2DOverlay { layer, .. } => overlay(layer, map),
        TransformBox { action: TransformAction::Start { diagram: d, .. } } => diagram(d, map),
        TransformBox { action: TransformAction::Resume { .. } } => Ok(()),
        StackBoxes { diagrams } => {
            for d in diagrams {
                diagram(d, map)?;
            }
            Ok(())
        }
        RequireProtocol { .. }
        | BeginScope
        | EndScope { .. }
        | EndSession
        | RegisterPrimitive { .. }
        | RegisterParamSurface { .. }
        | FormulaAsset { .. }
        | ShapeText { .. }
        | WrapText { .. }
        | BuildPositionedGlyphRun { .. }
        | GetGlyphOutline { .. }
        | ImportAsset { .. }
        | ImportPdfDoc { .. }
        | Sweep { .. }
        | IntersectSurfaces(_)
        | BuildPath2D { .. }
        | ParseSvgPath { .. }
        | BuildPixelAsset(_)
        | RegisterLoft { .. }
        | RegisterPolyhedron { .. }
        | RegisterRevolve { .. }
        | RegionFromPath { .. }
        | RegionFromField { .. }
        | ImportMesh3D { .. }
        | ProjectPoint { .. }
        | BeginAnim { .. }
        | FinishAnim { .. }
        | AbortAnim { .. }
        | MeshFromField3D { .. }
        | MeshFromImplicit { .. } => Ok(()),
    }
}

pub(crate) fn response(resp: &mut RpcResponse, map: &mut Map<'_>) -> Result<(), EngineError> {
    use RpcResponse::*;
    match resp {
        GlyphRunInfo { handle, .. }
        | Handle { handle }
        | AssetInfo { handle, .. }
        | PdfDocInfo { handle, .. }
        | Prepared { handle, .. } => map(handle),
        SplitHandles { negative, positive } => {
            map(negative)?;
            map(positive)
        }
        WrappedTextInfo { lines, .. } => {
            for line in lines {
                map(&mut line.handle)?;
            }
            std::result::Result::Ok(())
        }
        Diagram { diagram: d } | Done { diagram: d } => diagram(d, map),
        Items { .. } => std::result::Result::Ok(()),
        PdfReport { .. }
        | AnimSession { .. }
        | AnimReport { .. }
        | GlyphItems { .. }
        | GlyphPaths { .. }
        | CurveBranches { .. }
        | Points3D { .. }
        | BBox { .. }
        | ProjectedPt { .. }
        | SceneMeasure { .. }
        | RegionComponents { .. }
        | PointClasses { .. }
        | SignedDistances { .. }
        | Ok
        | Err { .. } => std::result::Result::Ok(()),
    }
}
