# MathDraw Core Primitives Reference (Core / Protocol v14)

> 中文版：[`PRIMITIVES.md`](../zh-CN/PRIMITIVES.md)

`MathDraw.Core` provides primitives for 2D and 3D mathematical graphics. It talks to `mathdraw-daemon` over a Unix socket using MessagePack RPC v15. PDF and SVG retain vector geometry. Imported or sampled images can appear inside a drawing.

## 1. Architecture & Module Surface

Four Haskell2010 modules (zero `LANGUAGE` pragmas) are exposed by the `mathdraw` library:

- `MathDraw.Core` exports drawing operations, records, accessors and the pure layout functions `hcat`, `vcat`, `strutX` and `strutY`. It also exports `defaultSvgSpec` for standard SVG precision.
- Import `MathDraw.Core.Tuning` for `TuningSpec` and its fields. Supply it through `viewTuning` in `ViewSpec`.
- `MathDraw.Core.Dual`: Standalone pure first-order forward-mode dual numbers (`Dual`, `constD`, `evalWithDeriv`, `evalSurfaceWithNormal`) for analytic derivatives and surface normals. It is intentionally not re-exported by `MathDraw.Core`; users import `MathDraw.Core.Dual` directly or via `MathDraw.Plain`.
- [`MathDraw.Plain`](PLAIN.md) re-exports all three modules and adds presets such as `defaultView` and `defaultTuning`, sampling and layout helpers.

See the [Plain/Core symbol index](SYMBOLS.md) for helpers such as `meshNode` and `rgb`. The Haskell list includes `drawError` and `withScope`, which produce `Draw` actions. It lists `runMathDraw` separately as the session runner, since it returns `IO`. Pure constructors, accessors, and box combinators are listed separately. The RPC list includes wire lifecycle requests and groups the three basic solids under `RegisterPrimitive`.

### Evaluation Model

- Executing a `Draw` action can send one or more requests. Some steps run locally.
  - `drawError`, which short-circuits locally without RPC;
  - `withScope`, which brackets a lexical pin scope with `BeginScope` / `EndScope`;
  - local argument validation guards (segment counts, `Mat4` length, `assetPixels` buffer bounds), which fail locally with `DrawError` before sending RPC.
- Pure scene constructors (`Scene3D`, `MeshNode`, `CurveNode`, `ViewSpec`), layout combinators for opaque `Box2D` values (`hcat`, `vcat`, `strutX`, `strutY`), and cached accessors (`assetSizePt`, `pdfDocPageCount`) perform zero RPCs.

### Parameter Order Convention

Mesh constructors such as `meshLoft`, `meshSweep`, and `meshRevolve` take their configuration record first. See each signature for the full argument order.

### Core Carrier Types

| Type | Role |
| --- | --- |
| `Draw a` | Daemon session computation with lexical `withScope` memory control |
| `Session` / `ResourceRef` | Live connection for sequential calls / a resource reference for scope transfer |
| `Region2` | Remote planar region with components and holes |
| `PreparedScene` / `MeshNodeId` | Retained scene / opaque ID of a mesh placement for frame updates |
| `Mesh3D` | Opaque remote handle to an oriented triangle mesh (`TriMesh3D`) |
| `Curve3D` | Pure 3D polyline points with optional analytical tangent vectors |
| `Asset2D` / `PdfDoc` | Vector, raster or text asset handle with cached dimensions / multi-page PDF handle |
| `GlyphRun` | Single glyph run with cached metrics for measurement, outline queries and repeated stamps |
| `Wrapped3D` | Surface-bound 3D decal handle attached to a `SurfaceInstance` with `ChartDomain` |
| `Scene3D` | Pure record, composed by concatenating each node category in order |
| `ViewSpec` | Camera, lighting, render visibility/fog, and optional `TuningSpec` |
| `Box2D` | Composable physical-`pt` layout tree of rendered panels and fixed struts |

### Fundamental Value Types

```haskell
type Pt2     = (Double, Double)
type Vec2    = (Double, Double)
type Pt3     = (Double, Double, Double)
type Vec3    = (Double, Double, Double)
type Mat4    = [Double]                          -- 16-element column-major 4x4 affine matrix
type Plane3D = (Double, Double, Double, Double)  -- ax + by + cz + d = 0

data DrawError = DrawError String String
data Viewport  = Viewport { vpWidthPt :: Double, vpHeightPt :: Double }
data Color     = Color Double Double Double Double  -- sRGB RGBA in [0, 1]
```

- Coordinates and dimensions labeled `pt` use PostScript points (bp), 72 per inch. Viewport dimensions must be positive and finite. Mesh dimensions use world units. Colors contain straight sRGB channels and opacity, each in `[0,1]`.
- `Mat4` is a 16-element column-major affine matrix. The Haskell client checks matrix length for mesh operations, scene nodes, and prepared-frame updates. The daemon validates affine and invertibility constraints as required by the operation. Frame updates also require a rigid rotation and translation.

### Forward-mode automatic differentiation

`MathDraw.Core.Dual` exports these types and functions. `MathDraw.Plain` re-exports them. `Dual` stores the value and first derivative in that order. `constD` lifts a constant with zero derivative. `evalSurfaceWithNormal` returns the point and the cross product of the two partial derivatives. Normalize that vector when a unit normal is required. `Eq` and `Ord` compare only the value. A zero cross product gives no unit normal.

Compatibility note: for display, the `Dual` implementation substitutes zero derivatives at guarded singular endpoints such as `sqrt 0`, `asin 1` and `acos (-1)`. This is not a classical derivative or a one-sided normal. The opt-in Lab `checkedDerivative` / `surfacePointNormalChecked` reject these active endpoints instead. See the [Lab reference](../../../lab/API_REFERENCE.md).

```haskell
data Dual = Dual !Double !Double

constD                :: Double -> Dual
dualVal               :: Dual -> Double
dualDeriv             :: Dual -> Double
evalWithDeriv         :: (Dual -> (Dual, Dual, Dual)) -> Double -> ((Double, Double, Double), (Double, Double, Double))
evalSurfaceWithNormal :: (Dual -> Dual -> (Dual, Dual, Dual)) -> Double -> Double -> ((Double, Double, Double), (Double, Double, Double))
```

## 2. Irreducible Primitives

### 2.1 Runtime Session & Scope

```haskell
withSession  :: FilePath -> (Session -> IO (Either DrawError a)) -> IO (Either DrawError a)
runInSession :: Session -> Draw a -> IO (Either DrawError a)
runMathDraw  :: FilePath -> Draw a -> IO (Either DrawError a)
withScope    :: ScopeExit a -> Draw a -> Draw a
drawError    :: DrawError -> Draw a

data ScopeExit a = ReleaseAll | TransferToParent (a -> [ResourceRef])
boxResources     :: Box2D -> [ResourceRef]
meshResource     :: Mesh3D -> ResourceRef
regionResource   :: Region2 -> ResourceRef
assetResource    :: Asset2D -> ResourceRef
pdfDocResource   :: PdfDoc -> ResourceRef
glyphRunResource :: GlyphRun -> ResourceRef
wrappedTextResources :: WrappedText -> [ResourceRef]
wrappedResource  :: Wrapped3D -> ResourceRef
preparedResource :: PreparedScene -> ResourceRef
```

- `runMathDraw` connects to the Unix socket and performs the Protocol v14 handshake. On session exit it attempts `EndSession` and closes the connection. Connection failures can raise an I/O exception.
- `withScope` brackets a lexical resource scope. `ReleaseAll` releases its references. `TransferToParent` selects references from the successful result and atomically transfers them one level outward. Invalid or expired references fail with `INVALID_HANDLE` even if the payload still resides in the LRU.
- `boxResources` extracts panel references from a layout tree. For example, `withScope (TransferToParent boxResources) buildFigure` lets the caller export the resulting box. `meshResource`, `regionResource`, `assetResource`, `pdfDocResource`, `glyphRunResource`, `wrappedResource`, and `preparedResource` are pure reference accessors.
- `drawError`: Short-circuits `Draw` locally with a structured `DrawError`.

Use one connection per worker. Call `runInSession` sequentially within the `withSession` callback.

### 2.2 3D Mesh Constructors

```haskell
meshCylinder     :: CylinderSpec -> Draw Mesh3D
meshSphere       :: SphereSpec -> Draw Mesh3D
meshCone         :: ConeSpec -> Draw Mesh3D
meshParamSurface :: ParamGridSpec -> Draw Mesh3D
meshPolyhedron   :: [Pt3] -> [[Int]] -> Draw Mesh3D
meshRevolve      :: RevolveSpec -> [(Double, Double)] -> (Double, Double) -> Int -> Draw Mesh3D
meshLoft         :: LoftSpec -> [[Pt3]] -> Draw Mesh3D
meshRegion       :: Region2 -> Draw Mesh3D
meshExtrude      :: ExtrudeSpec -> Region2 -> Draw Mesh3D
meshSweep        :: SweepSpec -> Profile2D -> Curve3D -> Draw Mesh3D
meshImport       :: MeshImportSpec -> FilePath -> Draw Mesh3D
```

- `meshPolyhedron vertices faces`: face vertex indices are **0-based** (`0 .. length vertices - 1`) with **counter-clockwise (CCW) outward-facing** winding under the right-hand rule.
- `meshRegion region` builds a planar thin sheet from all components of a `Region2` (empty `Region2` yields a valid empty `Mesh3D`). `meshExtrude spec region` extrudes every component along `+Z` by `extrudeHeight` (world units; watertight when `extrudeCapped = True`, and rejects invalid `ExtrudeSpec` even on an empty `Region2`).
- `meshRevolve opts profileRz (a0, a1) uSegs` rotates a radius-height profile about Z, in radians. `revolveClampFull` limits a full or longer turn to one revolution, preserving direction. For a partial turn, `revolveCapEnds = True` requires `revolveClosedV = True` and a simple, closed profile with nonzero area. Full turns omit redundant end caps. Unclamped multi-turn caps fail.
- Vector assets (LaTeX/Typst formulas, text glyphs, SVG) are converted to `Region2` via `regionFromAsset` before optional 2D booleans or `meshExtrude` extrusion.
- `meshParamSurface` sends the points and normals on each request. The daemon can reuse a registered mesh by content. Reuse the returned handle within the session to avoid resending the arrays.

#### Capability Matrix

| Constructor | Surface chart for UV operations | `ParameterGrid` edges | Conditions for a watertight solid |
| --- | --- | --- | --- |
| `meshCylinder` / `meshCone` | Yes (side wall) | Yes | When `cylCapped` or `coneCapped` is `True` for the respective solid |
| `meshSphere` | Yes | Yes | Yes |
| `meshParamSurface` | Yes | Yes | When topologically closed without self-intersection |
| `meshRevolve` | Yes | Yes | Full turn with closed profile or both ends on the axis, or a valid partial turn with both end caps |
| `meshLoft` | Yes | Yes | When `loftClosedU = True` and both end sections collapse to poles |
| `meshSweep` | Yes | Yes | When `ClosedProfile` with cap or closed spine |
| `meshPolyhedron` | No | No | When closed outward-oriented manifold |
| `meshRegion` | No | No | No (planar sheet) |
| `meshExtrude` | No | No | When `extrudeCapped = True` |
| `meshImport` | No | No | When input OBJ/STL is a closed watertight mesh |

### 2.3 Mesh Transforms, Attributes & Spatial Operators

```haskell
meshTransform       :: Mat4 -> Mesh3D -> Draw Mesh3D
meshInstanced       :: Mesh3D -> [(Mat4, Maybe (Double, Double, Double))] -> Draw Mesh3D
meshSetVertexColors :: [(Double, Double, Double)] -> Mesh3D -> Draw Mesh3D
meshSplit           :: SplitSpec -> Cutter -> Mesh3D -> Draw SplitResult
meshBool            :: BoolSpec -> BoolOp -> Mesh3D -> Mesh3D -> Draw Mesh3D
meshProject         :: Plane3D -> Maybe Vec3 -> Mesh3D -> Draw Mesh3D
```

- `meshTransform` applies an affine matrix and returns a new mesh for subsequent booleans, cuts, or bounds queries. To place an existing mesh in a scene, set `MeshNode.nodeTransform`. The original mesh handle remains available.
- `meshSetVertexColors` takes one sRGB triple per **attribute vertex**, including duplicated positions at normal or UV seams. The wrong count yields `VERTEX_COLOR_LENGTH_MISMATCH`. `meshInstanced` takes a transform and RGB per instance. Neither color array carries alpha. Set opacity on the material.
- `meshSplit spec (PlaneCutter plane opts) target` interprets `plane` as `(a,b,c,d)` for `a*x + b*y + c*z + d = 0`. The two results keep the nonpositive and nonnegative sides respectively. `planeCutEps` must be finite and positive and specifies a world-space distance after normalizing the plane. LightCut bounds the effective distance using the mesh scale. Use `SolverLightCut` for open targets or uncapped cuts. Capping requires closed section loops. `SolverManifold` requires a watertight target, caps the section, and accepts the default plane tolerance only. `SolverAuto` uses LightCut for plane cutters and Manifold for mesh or implicit cutters.
- Seam refinement commits only after paired validation and may retain the original cut if the staged seam fails coverage, orientation, or contact checks. Outline fitting uses verified curved intersections. Locked and discrete edges stay linear. See [architecture](../../dev/ARCHITECTURE.md#kernel-conventions).
- `meshSplit spec (MeshCutter cutter) target` requires two watertight solids. `splitPositive` is the intersection and `splitNegative` is the part of the target outside the cutter.
- `meshSplit spec (ImplicitCutter eq opts) target` splits a watertight target at `f = level`. `splitPositive` is the `f >= level` side, `splitNegative` the `f <= level` side. The cutter is sampled, so the boundary approximates the implicit surface.
- `meshBool spec op a b` combines watertight solids. `BoolDifference` subtracts `b` from `a`. Choose `SolverAuto` or `SolverManifold`. `SolverLightCut` only accepts a plane cutter and otherwise returns `SOLVER_INCOMPATIBLE`.
- `meshProject plane Nothing m` projects orthogonally onto the plane. `Just dir` projects along a nonzero direction, which must not be parallel to the plane.

### 3D fields and vertex updates

```haskell
meshUpdateVertices   :: [Pt3] -> Maybe [(Double, Double, Double)] -> Mesh3D -> Draw Mesh3D
meshFromField3D      :: Field3Spec -> Double -> FieldBoundaryMode -> ByteString -> Draw Mesh3D
meshFromImplicit     :: Field3Spec -> Double -> FieldBoundaryMode -> Int -> ImplicitEq -> Draw Mesh3D
meshSignedDistance3D :: SdfSignMode -> Mesh3D -> [Pt3] -> Draw [Double]
meshSignedField3D    :: SdfSignMode -> Mesh3D -> Field3Spec -> Draw ByteString
```

See [Core/Ops.hs](../../../haskell/src/MathDraw/Core/Ops.hs) and [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs).

- `meshUpdateVertices` takes positions in topology order. It returns a new mesh with recomputed normals and clears surface definitions. Colors may use topology or attribute vertex order. The caller needs to know the vertex order.
- `Field3Spec` counts grid samples including both endpoints, at least two per axis and at most 16,777,216 total. Use finite, strictly increasing bounds on each axis and a finite level. `meshFromField3D` reads exactly `nx * ny * nz * 8` bytes of little-endian `Double` values, X fastest and Z slowest. `meshSignedField3D` returns the same layout. Non-finite field samples fail with `NON_FINITE_GEOMETRY`.
- `FieldOpen` extracts the isosurface without box caps. `FieldCapBox` closes the part of the box where `f <= level`. Above 4,000,000 triangles including caps, extraction fails with `MESH_BUDGET_EXCEEDED`. For `meshFromImplicit` the projection count is clamped to 0–4. Only open mode applies the constrained Newton updates.
- For signed distances, orient the faces outward. Distances use mesh units, with negative values inside and zero within surface tolerance. `SdfPseudonormal` checks local watertightness and rejects open meshes with `OPEN_MESH_SDF`. It does not detect global self-intersections.
- `SdfWindingNumber` classifies a point as inside when the **signed** winding estimate is at least 0.5. Distant groups of triangles are approximated. Open or self-intersecting surfaces admit this classification, but it need not define a solid interior. Empty meshes fail with `EMPTY_MESH`. See [GenusMorphAnim.hs](../../../examples/plain/haskell/GenusMorphAnim.hs).

### 2.4 Spatial Intersections & Queries

```haskell
intersectSurfaces     :: SsiSpec -> ImplicitEq -> ImplicitEq -> Draw SsiResult
intersectCurveSurface :: Curve3D -> Mesh3D -> Draw [Pt3]
meshBounds            :: Mesh3D -> Draw (Pt3, Pt3)
projectPoint          :: CameraSpec -> Viewport -> Pt3 -> Draw (Maybe Pt2)
measureScene          :: CameraSpec -> Viewport -> Scene3D -> Draw (Maybe SceneMeasure)
```

- `ssiGridRes` is in `1..128`. `ssiTimeoutMs` takes positive milliseconds or `Nothing` for the daemon timeout. Symbolic results carry `Just SsiExact` or `Just SsiCandidatesOnly` in `ssiCompleteness`. Numerical results carry `Nothing`. The completeness flag refers to the symbolic result, not the accuracy of the traced polylines.
- `intersectSurfaces` returns `SsiResult { ssiBranches, ssiSingularities, ssiBackend, ssiCompleteness }`, invoking the CAS backend to anchor singularities. `ssiBackend` reports either `SsiSymbolic <backendIdentity>` or `SsiNumericalFallback <reason>` when CAS solving fails or times out. Set `SsiSpec.ssiRequireSymbolic = True` to fail immediately with `SSI_SYMBOLIC_UNAVAILABLE` instead of falling back to pure numerical SSI.
- Numerical branch coverage is separate: an empty `ssiBranches` means **sampled-none** in this box at this grid and tracing budget, never certified-empty, even with `Just SsiExact`. A non-empty list can also miss other components. For example, the sphere of radius 1/32 centered at (3/8,3/8,3/8) intersects the plane z=3/8 in a regular circle: resolution 4 misses it in the unit cube, whereas 32 detects it. Refinement can reveal branches but cannot certify absence. If disjointness matters, obtain an independent proof or report the result as unresolved. For native Rust diagnostics, `sample_implicit_intersection` returns the grid/tracing settings, retained seed count and maximum normalized residual at output vertices (not an error bound between vertices); Core RPC v15 does not carry these diagnostics.
- Numerical fallback traces regular curves and can return an empty result for an isolated contact. Request symbolic support when singularities matter and check the reported completeness. A near-tangent branch below the resolution set by the tolerance may be missed.
- `intersectCurveSurface` intersects polyline segments with mesh triangles and returns positions. `meshBounds` gives the minimum and maximum corners in mesh coordinates. Apply `meshTransform` first if the bounds should include a placement.
- `projectPoint` returns viewport coordinates in bp. A point outside the near/far range gives `Nothing`. A successful projection can be off the sides of the viewport or occluded.
- `measureScene cam viewport scene` measures projected mesh vertices, curve samples, 3D labels, and 3D markers. It includes approximate stroke and marker extents and skips hidden-line removal, shading, viewport clipping, 2D overlays, and surface decals. It returns `Nothing` if there are no finite 3D samples.
  - `smInkMin` / `smInkMax` give unclipped screen bounds in PostScript points. Both are `(0, 0)` when there are 3D samples but none can be projected.
  - `smDepthRange`: `(zMin, zMax)` camera-space depth extent along the view axis (`+` in front of `camEye`, `<= 0` behind `camEye`).
  - `smBehindCamera` is `True` when a perspective sample has depth at or below the near-zero threshold.
- `MathDraw.Plain` uses the measurements to fit a camera, choose margins, and set clip planes. See the [auto-framing reference](PLAIN.md#28-camera-auto-framing).

### 2.5 2D Asset Constructors, Import & Accessors

```haskell
assetImport            :: AssetImportKind -> FilePath -> Draw Asset2D
pdfDocOpen             :: FilePath -> Draw PdfDoc
pdfDocPage             :: Int -> PdfDoc -> Draw Asset2D
assetFormula           :: FormulaBackend -> String -> Draw Asset2D
shapeText              :: TextSpec -> String -> Draw GlyphRun
wrapText               :: TextSpec -> ParagraphSpec -> String -> Draw WrappedText
wrappedTextResources   :: WrappedText -> [ResourceRef]
glyphRunFromPositioned :: PositionedRunSpec -> [PositionedGlyph] -> Draw GlyphRun
glyphRunMetrics        :: GlyphRun -> TextMetrics
glyphRunResource       :: GlyphRun -> ResourceRef
glyphRunItems          :: GlyphRun -> Draw [PositionedGlyph]
assetGlyphRun          :: Color -> GlyphRun -> Draw Asset2D
glyphOutline           :: FontSpec -> GlyphId -> Draw [PathCmd]
glyphRunOutlines       :: GlyphRun -> Draw [[PathCmd]]
assetPath              :: [Path2DItem] -> Draw Asset2D
assetSvgPath           :: AssetFlattenSpec -> String -> Maybe Color -> Maybe StrokeStyle -> Draw Asset2D
assetPixels            :: PixelSpec -> ByteString -> Draw Asset2D

assetSizePt     :: Asset2D -> (Double, Double)
pdfDocPageCount :: PdfDoc -> Int
```

- `AssetAuto` recognizes SVG, PNG, JPEG, and PDF by extension. For PDF it returns the first page. To select a page, use `pdfDocOpen` and `pdfDocPage` with 1-based page numbers. `AssetSvg` and `AssetImage` call the SVG and raster loaders directly.
- `assetFormula` compiles raw document-body markup at its natural 10pt typographic size (scale at placement time via `Label3D` / `StampedAsset2D` / `UVRect`), without wrapping input in implicit `$...$` math delimiters:
  - `FormulaLaTeX`: compiles inside `\documentclass[10pt]{article}` with `\usepackage{amsmath,amssymb,graphicx}` and `\pagestyle{empty}` (`latex -no-shell-escape` + `dvisvgm --no-fonts --exact-bbox`). Wrap math expressions explicitly in `$...$`; standard text and `graphicx` commands (such as `\textit{...}`, `\rotatebox{angle}{...}`, `\scalebox{...}{...}`) work directly.
  - `FormulaTypst`: compiles raw Typst markup at `10pt` on an `auto`-sized transparent page (`#set page(width:auto,height:auto,margin:0pt,fill:none)`). Wrap math expressions explicitly in `$...$`; Typst markup such as `#rotate(...)` works directly.
- `assetPath items` uses mathematical coordinates (Y up). `assetSvgPath opts d fill stroke` takes SVG path data (Y down). For a complete SVG file use `assetImport AssetSvg path`. Both path constructors expand the stroke, including caps and miter tips in the tight bounds. Stamp at `assetSizePt` to preserve widths. The stamp origin follows the tight bounds.
- `AssetFlattenSpec` has a single field, `flattenCurveSteps`. The Haskell encoder `encFlattenSpec` sets a minimum of 2 steps. The same record also goes to `regionFromPath`. See [stroke geometry](#stroke-geometry).
- `assetPixels` takes a row-major `RGB8` or `RGBA8` `ByteString`. The width and height must be positive. The buffer must match the dimensions at 3 or 4 bytes per pixel and be at most 128 MiB. Use the asset with `Overlay2DLayer` or `wrapOnto`.
- Each overlay group applies `overlayClipRule` once to all its children, including stamps. With the default `FillNonZero`, nested rings of the same winding remain filled. Select `FillEvenOdd` to make alternate rings holes regardless of winding. A projected 3D decal also retains its own visible footprint.
- `assetSizePt` and `pdfDocPageCount` are pure O(1) accessors reading metadata cached in the Haskell handle at creation time (zero RPCs).

### 2.6 Surface UV Wrapping & Unwrapping

```haskell
wrapOnto :: Mesh3D -> UVRect -> WrapSpec -> WrapStyle -> WrapSource -> Draw Wrapped3D
unwrapUV :: Mesh3D -> Viewport -> Maybe UVView -> [UVItem] -> Draw Box2D
```

- `wrapOnto host (UVRect u0 u1 v0 v1) opts style source` takes the **two U bounds first**, then the two V bounds. For example, `UVRect (-1) 1 0.2 0.8` spans U from −1 to 1 and V from 0.2 to 0.8. The host needs a usable surface chart. The result is a decal to include in `sceneWrapped`.
- `WrapPolygon` takes at least three finite points. Both it and `WrapRegion` use local unit-square coordinates. The mapping is `(u0 + x*(u1-u0), v0 + y*(v1-v0))`. A region keeps its islands and holes. `WrapAsset` uses the asset’s normalized extent.
- `unwrapUV host vp Nothing items` maps curves and decals onto a 2D chart, splitting at periodic seams. With `Just (UVView view sourceVp scene)`, include the corresponding items in the source scene. Visibility and foreground transmission come from that view. `vp` sizes the output. See [DecalVisibilityDemo.hs](../../../examples/plain/haskell/DecalVisibilityDemo.hs).

### 2.7 Pure Scene Assembly, View Configuration & 2D Box Layout (4 Pure Box Ops)

```haskell
hcat   :: [Box2D] -> Box2D
vcat   :: [Box2D] -> Box2D
strutX :: Double -> Box2D
strutY :: Double -> Box2D
```

- `Scene3D` carries only geometric nodes (`sceneMeshes`, `sceneCurves`, `sceneWrapped`, `sceneLabels`, `sceneMarkers3d`, `sceneOverlays2d`) with associative `Semigroup`/`Monoid` list concatenation.
- `hcat` centers each child vertically and places children left to right. `vcat` centers them horizontally and places them top to bottom. `strutX` and `strutY` reserve blank space in bp.
- `MeshNode` uses `nodeMesh`, `nodeTransform`, `nodeMaterial`, `nodeSilhouette`.
  - `MaterialSpec` supports `matBackColor :: Maybe Color` (distinct back-face tint) and `matMeshEdge :: Maybe MeshEdge` (`TriangleEdges StrokeStyle | ParameterGrid StrokeStyle`).
  - `SilhouetteSpec` controls `visibleOutline` and `hiddenOutline`.
- `CurveNode` uses `curveGeometry :: Curve3D`, `curveVisible`, `curveHidden`, `curveColors`, `curveMarkers`.
  - `CurveMarker.markerPos` is the **normalized arc-length fraction** along the polyline, clamped to `[0.0, 1.0]`.
  - `ScreenMarker` and `ArrowMarker` size the asset in bp. `ArrowMarker` rotates the asset’s +X axis to follow the projected tangent. `ConeMarker3D` uses world units and trims the shaft at endpoints. At the start it points backward. See [marker alignment](COOKBOOK.md).
  - Leave `curveTangents` empty or supply one tangent per point. For `curveColors = Just cs`, supply a color per point.
- `curveHidden` and `hiddenOutline` independently take a `Maybe HiddenStroke`. Use `Nothing` to omit hidden segments. The default `HiddenLine` for curves counts translucent and opaque blockers. The default `OpaqueOnly` for external outlines counts opaque blockers. Outlines always test their own surface.
  - `Just (InScene pen)` draws the hidden segment before its nearest covering fills in paint order. Each translucent layer composites once. Opaque cover hides the segment completely.
  - `Just (AboveFills pen)` draws hidden segments after the 3D fills. Visible segments retain their own style. Later 2D annotations still draw over the line.
  - Both placements preserve pen opacity and use bp for width and dash lengths. `curveColors` replaces the pen RGB with interpolated vertex colors. Dash phase follows the projected curve.
  - For example, use `SilhouetteSpec (Just vis) (Just (AboveFills (StrokeStyle (Color 1 0.8 0.3 0.9) 0.32 [1.8, 1.3] JoinRound CapRound 4)))`. Set `outlineVisibility = HiddenLine` to select the hidden pen behind a translucent external part.
- `ViewSpec` carries `viewCamera`, `viewLighting`, `viewRender` (`curveVisibility`, `outlineVisibility`, `bgColor`, `renderFog`), and `viewTuning :: Maybe TuningSpec`.
  - `CameraSpec` uses a **right-handed** coordinate system (`look_at_rh`) with default up vector `(0, 0, 1)` (`+Z` up), automatically falling back to `(0, 1, 0)` when the viewing direction is nearly collinear with the Z axis.

### 2.8 Rendering & Shipout

```haskell
renderScene   :: ViewSpec -> Viewport -> Scene3D -> Draw Box2D
renderOverlay :: Viewport -> Overlay2DLayer -> Draw Box2D
shipoutPdf    :: FilePath -> PdfSpec -> Box2D -> Draw PdfReport
shipoutSvg    :: FilePath -> SvgSpec -> Box2D -> Draw ()
shipoutGlb    :: FilePath -> Scene3D -> Draw ()
transformBox  :: BoxTransform -> Box2D -> Draw Box2D
stackBoxes    :: [Box2D] -> Draw Box2D
beginAnim     :: FilePath -> MdvaSpec -> Int -> Draw Word64
pushAnimFrame :: Word64 -> Int -> Box2D -> Draw ()
finishAnim    :: Word64 -> Draw AnimReport
abortAnim     :: Word64 -> Draw ()
shipoutMdva   :: FilePath -> MdvaSpec -> Int -> (Int -> Draw Box2D) -> Draw AnimReport
```

- `renderOverlay` turns a 2D layer into a panel. `renderScene` projects a scene with the supplied view. For PDF and SVG, the page includes 14 bp of margin on each side of the assembled layout.
- `Label3D` places the bottom-left of an asset at `project(labelAnchor) + labelOffsetPt` in the panel. `TexLabel` supplies a separate LaTeX baseline for the optional `.pdf_tex` overlay.
- `shipoutSvg path defaultSvgSpec panel` uses 0.01 pt mesh coordinates, 0.0001 pt details and mean RGB8 colour per source triangle. `svgMeshErrorPt` bounds extra mesh displacement in pt (finite and nonnegative). `svgColorError` bounds each RGB8 component change (integer 0 to 255). Both default to zero. Invalid input raises `INVALID_SVG_SPEC`. Glyph outlines are reused and bitmaps remain images. See [SVG output](../../dev/SVG.md).
- `shipoutGlb` exports `sceneMeshes` only, applying `nodeTransform` to the exported mesh positions and normals (2D overlays, curves, and labels are not exported to `.glb`).
- `transformBox` preserves layout and paint order. `stackBoxes` stacks a nonempty list of equal-sized single panels in paint order.
- `beginAnim` creates one active animation per connection and returns a `Word64` ID. Workers may submit frames by zero-based index using `pushAnimFrame`. Use the same canvas size throughout and limit outstanding out-of-order frames. Only the creating session can call `finishAnim` or `abortAnim`.
- `shipoutMdva path spec frameCount frameAt` writes MDVA v1.1. It calls `frameAt k` for `0 <= k < frameCount` and submits each frame inside `withScope ReleaseAll`. The scope releases its references after submission. Frame generation errors trigger a best-effort abort. The daemon publishes the temporary file atomically on success. For a standalone HTML player, run `mathdraw wrap-html <IN.mdva> <OUT.html> [--title TITLE]`.
- With per-frame compression, `shipoutMdva` can select reference-frame deltas and indexed mesh edges while preserving the selected coordinate precision and draw order. The standalone HTML embeds the MDVA bytes in Base122. Compressed frames require a browser with native `DecompressionStream("deflate-raw")`. The player checks decompressed lengths and frame CRCs.
- MDVA preserves distinct per-vertex colours for `Gouraud` as straight sRGB RGBA8. The HTML player interpolates these colours inside triangles. `meshPolyhedron` constructs face normals, so adjacent faces can still differ in brightness. For continuous lighting, supply smooth normals via `meshParamSurface`.

### Selecting and editing projected content

[Core/Transform.hs](../../../haskell/src/MathDraw/Core/Transform.hs) declares `transformBox`, `Selection`, `BoxTransform`, `PaintView`, `BandView`, `Edit` and the operations below. [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) declares `SvgSpec`, `defaultSvgSpec`, `RdoProfile`, `IsoBandSpec`, `ContourSpec` and `ScalarChannel`. [Core/Scene.hs](../../../haskell/src/MathDraw/Core/Scene.hs) declares `shipoutSvg` and `stackBoxes`. Import these from `MathDraw.Core`.

```haskell
allOf, anyOf                                           :: [Selection] -> Selection
exceptFor                                              :: Selection -> Selection
atPanel, atStack, atChild                              :: [Int] -> Selection
fromNode                                               :: SourceNode -> Selection
roles                                                  :: [PaintRole] -> Selection
formIs                                                 :: PaintForm -> Selection
visiblePen, hiddenPen, hiddenInScene, hiddenAboveFills :: Selection

keepOnly            :: Selection -> BoxTransform
makeBands           :: Selection -> IsoBandSpec -> BoxTransform
makeContours        :: Selection -> ContourSpec -> BoxTransform
simplifyPaths       :: Selection -> RdoProfile -> BoxTransform
rewrite             :: Selection -> (PaintView -> Either DrawError Edit) -> BoxTransform
withTransformBudget :: Word64 -> BoxTransform -> BoxTransform

viewSource                                   :: PaintView -> SourceNode
viewRole                                     :: PaintView -> PaintRole
viewForm                                     :: PaintView -> PaintForm
viewPen                                      :: PaintView -> PenClass
viewPanel, viewStack, viewChild, viewDerived :: PaintView -> [Int]
viewStrokeId                                 :: PaintView -> Word64
viewArc                                      :: PaintView -> (Double, Double)
viewPhase                                    :: PaintView -> Double
viewStart, viewEnd                           :: PaintView -> Endpoint
viewPath                                     :: PaintView -> Maybe Path2DItem
viewBand                                     :: PaintView -> Maybe BandView
bandLevel, bandLevels                        :: BandView -> Int
bandRange                                    :: BandView -> (Double, Double)
bandColor                                    :: BandView -> Color
bandFillRule                                 :: BandView -> FillRule
bandRegions                                  :: BandView -> [ProfileRegion]
```

The `ink` selection keeps strokes and 3D arrows. Only the visible spans of the second curve are simplified. [Panel B on page 118 of the compendium](../../dev/ARCHITECTURE.md#post-projection-transforms) shows what happens when only `linesOnly` matches are kept. The arrowhead is filtered out and the interval it covered stays empty.

```haskell
let linesOnly = allOf [roles [CurveRole, OutlineRole, EdgeRole], formIs StrokeForm]
    ink = anyOf [linesOnly, roles [MarkerRole]]
    detail = allOf [linesOnly, visiblePen, fromNode (CurveAt 1)]
    program = keepOnly ink <> simplifyPaths detail (RdoProfile 0.25 0.25 0.01)
result <- transformBox (withTransformBudget (64 * 1024 * 1024) program) panel
shipoutSvg "ink.svg" defaultSvgSpec result
```

- `mempty` preserves the input. `p <> q` runs `p` first, then matches `q` against the result. Each step visits its initial matches once. `keepOnly` discards unmatched paint, with independent selection of fill and stroke.
- `allOf []` matches everything, `anyOf []` matches nothing and `exceptFor` complements a selection. All indices start at zero. `atPanel` matches an exact layout path including strut positions. `atStack` matches the stack path from outside in, `atChild` the source's internal path. The root is `[]`. `fromNode` selects an input index within a category. Separate placements of a shared mesh have distinct `MeshAt` indices. Arrows on a curve retain its `CurveAt` source with `MarkerRole`.
- `roles` tests origin, `formIs` tests current form and `hiddenPen` includes both hidden placements. `viewDerived` tracks successive output indices. `viewStrokeId` identifies a source chain. `viewArc` and `viewPhase` give projected arc interval and initial dash phase in pt.
- `makeBands` and `makeContours` require `MeshForm` with constant opacity per facet. Levels must be positive integers, gamma positive and minimum area nonnegative in pt². All floating inputs must be finite. `ChannelAutoPca r` takes a fraction in [0,1] and reports `SCALAR_VARIANCE_TOO_LOW` if the leading direction explains too little variance. Constant fields produce one band. `bandLevel` starts at zero, `bandLevels` gives the requested count, `bandRange` uses the source scalar units and `bandRegions` contains disjoint components with holes within one coverage layer.
- `simplifyPaths` requires `StrokeForm`. `RdoProfile` takes finite nonnegative values for maximum geometric error (pt), coordinate step (pt, zero disables quantization) and rate weight. Bands change shading. Positive error and quantum allow nearby samples to be shared and narrow gaps to close. The fitting bound applies to geometry before export, excluding colour and output quantization.
- `rewrite` accepts paths or bands. `Right Keep` retains an item, `Right (Replace [])` removes it and `Replace paths` inserts paths in order at the same position under the parent clip and opacity. Clipped, occluded, arrow and join endpoints are protected. Unsafe expansion raises `UNSAFE_STROKE_EXPANSION`. `Left` aborts the operation and leaves the input usable.
  - For independent brush strokes, return one `Path2DItem` per stroke in `Replace`. The motion estimate counts the jump between `MoveTo` subpaths within an item, which can enlarge the clipping envelope.
- `withTransformBudget` takes bytes. The smallest limit applies, including the daemon's `--max-transform-mb` (512 MiB by default). Zero allows no workspace. Exhaustion reports `TRANSFORM_BUDGET_EXCEEDED`. A separate visibility budget applies per view. `TransformBox` submits the program with `Start`, returns `Items` only for nonempty brush batches and accepts one `Resume` per batch. `Done` publishes the layout. Each message is limited to 256 MiB.

### Text runs and PDF policy

The public facade is `haskell/src/MathDraw/Core.hs`. See `Core/Text.hs` for run operations, `Core/Types.hs` for records and `Core/Scene.hs` for export. The [executable proof](../../../scripts/text_audit/TextProof.hs) transfers a panel across a scope. The [multiline example](../../../haskell/test/TextSpec.hs) preserves blank lines and trailing breaks.

- `shapeText` uses bundled Liberation Sans or a file, a zero-based collection face and design-space axes. A run has one direction. Empty features preserve standard kerning and ligatures. Language, four-letter script and direction are optional. Missing glyphs, control characters, line breaks, invalid faces and unknown axes fail explicitly. There is no automatic font fallback. Limits are 65,536 characters and 65,536 glyphs per run, 256 KiB of UTF-8 and 64 MiB per font file.
- `wrapText` breaks plain multi-line text into aligned `WrappedLine` runs (each reusing a `GlyphRun` handle with its relative baseline origin and UTF-8 byte range) plus aggregate `ParagraphMetrics`. Break opportunities follow UAX #14 plus optional TeX Liang English hyphenation (`paraHyphenation`, enabled by default in `MathDraw.Plain`'s `defaultParagraph`). `WrapOptimalFit` uses scale-normalized SMAWK global ragged-line optimization and falls back to `WrapFirstFit` whenever a breakable line would exceed `paraMaxWidthPt`; only a single unbreakable fragment may exceed `paraMaxWidthPt`. `paraLineHeightFactor = 1.0` equals the font's native `ascent - descent + line_gap`; consecutive blank lines collapse TeX-style into a single paragraph break advancing by `line_step + paraParagraphGapPt`.
- Coordinates are PostScript points, right and up positive. Size must be finite and positive. The baseline starts at (0,0), descent is nonpositive and `inkBounds` gives optional (left,bottom,right,top) extents. Whitespace may advance without ink. An empty asset has a nominal one-em square size. Other assets use tight ink bounds. At natural size, add the lower-left ink offset to the baseline. For a resized stamp, scale each component of that offset by the corresponding axis scale. `glyphRunMetrics` and `glyphRunResource` are local. Transfer a run, asset or box one scope at a time as needed.
- `glyphOutline` returns one-em curves for a GID. `glyphRunOutlines` returns positioned point coordinates grouped by glyph, including empty paths, quadratics and cubics. Boolean operations and extrusion consume geometry. The geometry consumer selects flattening precision.
- `glyphRunFromPositioned` accepts one instance and final origins in a batch and bypasses shaping. Apply (a x+c y,b x+d y) to the sized local point, then add its origin. Use finite invertible matrices. Offsets are already included. Supply total logical advance separately. Preserve the returned fingerprint to detect a changed font. Optional source mapping uses zero-based half-open UTF-8 byte ranges. Repeated ranges share a cluster. Unique ranges must partition the source. Supply Nothing for both source and all ranges when unknown. Errors include `INVALID_CLUSTER`, `INVALID_GLYPH`, `FONT_MISMATCH` and `TEXT_LIMIT`.
- `PdfOutlines` emits geometry. `PdfPreferEmbedded` tries subsetting and reports any permitted outline fallback. `PdfRequireEmbedded` requires embedding semantic stamps and billboards included in export preflight. Glyphs without reliable Unicode mappings can still embed and count toward `pdfUnmappedGlyphs`. Reports count entire runs for partially clipped stamps. Conflicting, restricted, no-subsetting and bitmap-only permissions fail conservatively. Verified formats include static TrueType, CFF, TTC and static instances of variable TrueType. Formula paths, imported pages, UV decals, solids and hand-drawn paths remain geometry. Check `pdfEmbeddedGlyphs`, `pdfUnmappedGlyphs` and actual extraction separately.
- `pdfTexLabels = Nothing` writes PDF alone. `Just []` writes the companion file even without labels. TexLabel takes a zero-based panel, a panel-local baseline and trusted LaTeX. For a sidecar, the PDF basename must use ASCII letters, digits, dots, underscores or hyphens and end in `.pdf`. Load `graphicx` and `trimclip` in LaTeX and call `\input{plot.pdf_tex}` where LaTeX can find the referenced PDF. Reports contain font instances, subset bytes, occurrences and fallback reasons. A failure preserves the previous PDF.
- PDF imports retain page margins. `pdfDocPage` is one-based. Conversion rebuilds graphics and cannot preserve arbitrary fonts, images or effects. Normal and prepared scenes paint layers in order, with paths, stamps and groups in `overlayNodes` order.

### 2.9 Prepared scene frames

```haskell
prepareScene         :: Scene3D -> Draw PreparedScene
preparedMeshNodes    :: PreparedScene -> [MeshNodeId]
renderPreparedFrame  :: PreparedScene -> ViewSpec -> Viewport -> [NodeUpdate] -> Draw Box2D
measurePreparedFrame :: PreparedScene -> CameraSpec -> Viewport -> [NodeUpdate] -> Draw (Maybe SceneMeasure)

data NodeUpdate = NodeUpdate
  { updateNode      :: MeshNodeId
  , updateTransform :: Maybe Mat4
  , updateMaterial  :: Maybe MaterialSpec
  }
```

`prepareScene` validates and retains the scene and its dependencies. `preparedMeshNodes` returns opaque IDs in input mesh order. Pass a node at most once per request. A supplied transform is an absolute rigid pose in the same column-major format as `nodeTransform`. A supplied material replaces the base material. Unspecified fields come from the prepared scene, so frames can be measured or rendered independently.

Render and export a frame within `withScope ReleaseAll` to reclaim its temporary panel. The same panel can be exported to PDF and SVG in that scope. Memory admission for prepared scenes and frame panels uses the configured daemon cache budget and reports `CACHE_BUDGET_EXCEEDED` if reclamation cannot make enough room. The default is 512 MiB, adjustable with `mathdraw daemon --max-cache-mb N`. The cache size is an eviction target for raw meshes and assets. Live references can keep them above that target. See [architecture guide](../../dev/ARCHITECTURE.md#prepared-scenes-and-frame-output).

### 2D Regularized Regions

```haskell
regionFromPath       :: FillRule -> AssetFlattenSpec -> [PathCmd] -> Draw Region2
regionFromAsset      :: Double -> Asset2D -> Draw Region2
regionFromField      :: Field2Spec -> Double -> ByteString -> Draw Region2
regionBool           :: RegionOp -> Region2 -> Region2 -> Draw Region2
regionComponents     :: Region2 -> Draw [ProfileRegion]
regionSign           :: Region2 -> [Pt2] -> Draw [PointClass]
regionSignedDistance :: Region2 -> [Pt2] -> Draw [Double]
```

- `Region2` is an opaque daemon-cached handle representing a canonicalized 2D point set (math Y-up: CCW outer rings, CW hole rings; supports empty sets, multiple disjoint islands, and islands nested inside holes) with lexical `withScope` lifetime management.
- `regionFromPath rule flatten cmds` flattens curves, closes open subpaths and regularizes overlaps with `FillNonZero` or `FillEvenOdd`.
- `regionFromAsset h asset` takes the union of filled vector contours and preserves aspect ratio at height `h` in world units. Text uses glyph geometry. Raster sources fail with `INVALID_ASSET`.
- `regionFromField spec level bytes` extracts the sublevel set `f <= level` by Marching Squares, including boundary closure and saddle disambiguation. Use at least two samples per axis, strictly increasing finite bounds and a finite level. Supply exactly `fieldCols * fieldRows * 8` bytes (at most 128 MiB) of little-endian `Double` values, X fastest. A cell with any non-finite sample is excluded.
- `regionBool` takes `RegionUnion`, `RegionIntersect`, `RegionDifference` or `RegionXor`. Operations use local coordinates to reduce rounding error under large translations.
- `regionComponents` returns outer and hole rings. `regionSign` returns `PtInside`, `PtBoundary` or `PtOutside`. `regionSignedDistance` measures distance to the polygonal boundary, negative inside, zero within boundary tolerance and positive outside. For a finite query on an empty region the result is positive infinity.

### Applying a color function

Evaluate colors in Haskell and attach the results to geometry.

| Target | Representation | Boundary |
| --- | --- | --- |
| 3D surface | `meshSetVertexColors` and `Gouraud` for PDF Type 4 shading, or `wrapOnto` for a decal | The visible geometry determines the silhouette and holes. |
| Regular 2D field | A planar `meshParamSurface` with vertex colors viewed orthographically along Z | The mesh defines the domain. |
| Arbitrary 2D region | Place an `assetPixels` heatmap inside an `Overlay2DLayer` with a clip from `regionComponents`. | The clip is vector geometry. The interior remains an image. |
| Curve | `curveColors` for a 3D curve, separate `Path2DItem` segments for 2D | The scene resolves 3D visibility. `overlayClip` clips the 2D layer. |

`meshRegion` triangulates the boundary without adding interior field samples. For a fully vector gradient on an irregular domain, supply a mesh with the desired interior samples and holes. See [Type 4 output](../../dev/PDF_TYPE4.md) and [Region2Demo.hs](../../../examples/plain/stress/Region2Demo.hs).

## 3. Daemon Protocol v14 (`RpcRequest`)

- **Session & Scope**: `RequireProtocol` (`version: 14`), `BeginScope`, `EndScope` (`transfer`), `EndSession`
- **3D Mesh Construction**: `RegisterPrimitive` (`Cylinder` / `Sphere` / `Cone`), `RegisterParamSurface`, `RegisterPolyhedron`, `RegisterRevolve`, `RegisterLoft`, `RegisterRegion`, `RegisterExtrude`, `Sweep`, `ImportMesh3D`, `BuildInstancedMesh`, `MeshFromField3D`, `MeshFromImplicit`
- **2D Regularized Regions**: `RegionFromPath`, `RegionFromAsset`, `RegionFromField`, `RegionBool`, `RegionComponents`, `RegionSign`, `RegionSignedDistance`
- **3D Mesh Ops & Queries**: `TransformMesh`, `UpdateMeshVertices`, `MeshSignedDistance3D` (`query.kind = Points` for `meshSignedDistance3D`, `Grid` for `meshSignedField3D`), `SetVertexColors`, `Split`, `BoolOp`, `ProjectMesh`, `IntersectSurfaces`, `IntersectCurveSurface`, `BoundingBox`, `ProjectPoint`, `MeasureScene`
- **2D Assets**: `ImportAsset`, `ImportPdfDoc`, `ExtractPdfPage`, `FormulaAsset`, `ShapeText`, `WrapText`, `BuildPositionedGlyphRun`, `GetGlyphRunItems`, `BuildGlyphRunAsset`, `GetGlyphOutline`, `GetRunOutlines`, `BuildPath2D`, `ParseSvgPath`, `BuildPixelAsset`
- **UV Mapping & Rendering**: `WrapWith`, `UnwrapItems`, `Render2DOverlay`, `RenderWith`, `TransformBox`, `StackBoxes`
- **Prepared scenes**: `PrepareScene`, `MeasurePreparedFrame`, `RenderPreparedFrame`
- **Export & Animation**: `ExportPdf`, `ExportSvg`, `ExportGlb`, `BeginAnim`, `PushAnimFrame`, `FinishAnim`, `AbortAnim`

`ExportPdf` takes `path`, `diagram` and `pdf_spec`. Set `text_mode` and nullable `tex_labels` inside `pdf_spec`. Success has `status: PdfReport` and carries the result in `report`. See [protocol.rs](../../../crates/mathdraw-daemon/src/protocol.rs) for the wire fields.

## 4. Core Data Types & Record Fields Appendix

For these declarations and the signatures above, import `MathDraw.Core`, `MathDraw.Core.Tuning (TuningSpec(..))`, `Data.Word (Word8, Word64)` and `Data.ByteString (ByteString)`. `GlyphRun` is opaque.

### 4.1 Geometry & Spec Records

```haskell
data CylinderSpec = CylinderSpec
  { cylCenter :: Pt3
  , cylRadius :: Double
  , cylZMin   :: Double
  , cylZMax   :: Double
  , cylUSegs  :: Int
  , cylVSegs  :: Int
  , cylCapped :: Bool
  }

data SphereSpec = SphereSpec
  { sphCenter :: Pt3
  , sphRadius :: Double
  , sphUSegs  :: Int
  , sphVSegs  :: Int
  }

data ConeSpec = ConeSpec
  { coneCenter       :: Pt3
  , coneBottomRadius :: Double
  , coneTopRadius    :: Double
  , coneHeight       :: Double
  , coneUSegs        :: Int
  , coneVSegs        :: Int
  , coneCapped       :: Bool
  , coneApexEpsRatio :: Double
  }

data ParamGridSpec = ParamGridSpec
  { paramUCount    :: Int
  , paramVCount    :: Int
  , paramURange    :: (Double, Double)
  , paramVRange    :: (Double, Double)
  , paramPoints    :: [Pt3]
  , paramNormals   :: [Vec3]
  , paramUPeriodic :: Bool
  , paramVPeriodic :: Bool
  }

data LoftSpec      = LoftSpec
  { loftUSegs    :: Int
  , loftVSubdivs :: Int
  , loftClosedU  :: Bool
  , loftSmoothV  :: Bool
  }
data ExtrudeSpec   = ExtrudeSpec
  { extrudeHeight :: Double
  , extrudeVSegs  :: Int
  , extrudeCapped :: Bool
  }
data ProfileRegion = ProfileRegion { profileOuter :: [Pt2], profileHoles :: [[Pt2]] }
data FillRule      = FillNonZero | FillEvenOdd
data RegionOp      = RegionUnion | RegionIntersect | RegionDifference | RegionXor
data PointClass    = PtOutside | PtBoundary | PtInside
data Field2Spec    = Field2Spec
  { fieldCols :: Int
  , fieldRows :: Int
  , fieldMin  :: Pt2
  , fieldMax  :: Pt2
  }
data Field3Spec    = Field3Spec
  { field3Nx  :: Int
  , field3Ny  :: Int
  , field3Nz  :: Int
  , field3Min :: Pt3
  , field3Max :: Pt3
  }
data FieldBoundaryMode = FieldOpen | FieldCapBox
data SdfSignMode       = SdfWindingNumber | SdfPseudonormal
data Profile2D         = ClosedProfile [Pt2] | OpenProfile [Pt2]
data SweepSpec         = SweepSpec
  { sweepCap        :: Bool
  , sweepClosed     :: Maybe Bool
  , sweepClosureEps :: Double
  }
data RevolveSpec       = RevolveSpec
  { revolveClampFull :: Bool
  , revolveClosedV   :: Bool
  , revolveCapEnds   :: Bool
  }
data GeometrySolver  = SolverAuto | SolverLightCut | SolverManifold
data BoolOp          = BoolUnion | BoolIntersect | BoolDifference
data BoolSpec        = BoolSpec { boolSolver :: GeometrySolver, boolCreaseAngleDeg :: Double }
data PlaneCutSpec    = PlaneCutSpec { planeCutCap :: Bool, planeCutEps :: Double }
data ImplicitCutSpec = ImplicitCutSpec
  { implicitCutEdgeLength :: Maybe Double
  , implicitCutLevel      :: Double
  , implicitCutTolerance  :: Maybe Double
  }
data Cutter         = PlaneCutter Plane3D PlaneCutSpec | MeshCutter Mesh3D | ImplicitCutter ImplicitEq ImplicitCutSpec
data SplitSpec      = SplitSpec { splitSolver :: GeometrySolver, splitCreaseAngleDeg :: Double }
data SplitResult    = SplitResult { splitNegative :: Mesh3D, splitPositive :: Mesh3D }
data MeshImportSpec = MeshImportSpec
  { importCreaseAngleDeg   :: Double
  , importRecomputeNormals :: Bool
  , importNormalizeUnit    :: Bool
  }
newtype ImplicitEq = ImplicitEq String
data SsiSpec       = SsiSpec
  { ssiBbox            :: (Pt3, Pt3)
  , ssiGridRes         :: Int
  , ssiTimeoutMs       :: Maybe Int
  , ssiMaxNewtonIters  :: Int
  , ssiTol             :: Double
  , ssiMaxTraceSteps   :: Int
  , ssiRequireSymbolic :: Bool
  }
data SsiBackend      = SsiSymbolic String | SsiNumericalFallback String
data SsiCompleteness = SsiExact | SsiCandidatesOnly
data SsiResult       = SsiResult
  { ssiBranches      :: [Curve3D]
  , ssiSingularities :: [Pt3]
  , ssiBackend       :: SsiBackend
  , ssiCompleteness  :: Maybe SsiCompleteness
  }
data SceneMeasure   = SceneMeasure
  { smInkMin       :: Pt2
  , smInkMax       :: Pt2
  , smDepthRange   :: (Double, Double)
  , smBehindCamera :: Bool
  }
```
#### Field Contracts & Valid Ranges (4.1)

- Use finite world coordinates. Cylinders and cones run along +Z. A cylinder needs a positive radius and `cylZMax > cylZMin`. A sphere needs a positive radius. A cone needs positive height, two nonnegative radii and at least one positive radius. `coneApexEpsRatio` is in `[0,0.1]`. It replaces an exactly zero radius by the larger radius times the ratio. Zero preserves a true apex.
- Haskell accepts U/V subdivision counts from 3/1 for a cylinder or cone and 3/2 for a sphere. The generated cylinder and cone have at least 8 angular intervals. The sphere has at least 12 angular and 8 latitude intervals.
- `ParamGridSpec` counts **samples**, at least two per axis. Supply `paramUCount * paramVCount` finite positions, U fastest. Give one normal per position or `paramNormals = []` to derive normals from the grid. Match the seam samples on periodic axes. Parameter endpoints and their difference must be finite; a zero span or a step that underflows to zero is invalid. Descending ranges are supported. The daemon returns `INVALID_GRID` for malformed grids without issuing a mesh handle.
- `meshLoft` takes at least two nonempty sections. Only end sections of a closed-U loft may collapse to poles. At least one section must remain noncollapsed. `loftUSegs` starts at 3 for closed U or 1 for open U. `loftVSubdivs >= 1`. Smooth V uses Catmull–Rom with three or more sections.
- `meshExtrude` requires finite `extrudeHeight > 0` and `extrudeVSegs >= 1`. `meshRevolve` needs at least two finite `(r,z)` points with `r >= 0`, `uSegs >= 3` and an absolute finite angular span of at least `1e-12` rad. Loft and revolution use at least 8 U intervals.
- **`Profile2D` / `SweepSpec`**: `ClosedProfile` (`>= 3` points) or `OpenProfile` (`>= 2` points) in the local 2D Frenet/RMF cross-section frame; `sweepClosed = Nothing` auto-detects spine closure within `sweepClosureEps` (world units).
- **`BoolSpec` / `SplitSpec` / `ImplicitCutSpec` / `MeshImportSpec`**: Crease angles (`boolCreaseAngleDeg`, `splitCreaseAngleDeg`, `importCreaseAngleDeg`) are in degrees `[0, 180]`. `ImplicitCutSpec`: `implicitCutEdgeLength` (optional target edge length in world units), `implicitCutLevel` (isosurface threshold `f = level`), `implicitCutTolerance` (optional refinement tolerance). `MeshImportSpec`: supports `.obj` and `.stl`; `importNormalizeUnit = True` centers the axis-aligned bounding box at the origin and scales its longest side to 2 for nondegenerate meshes.
- **`SsiSpec`**: `ssiBbox = (minPt, maxPt)` with finite ordered bounds, `ssiGridRes` in `1..128`, `ssiTimeoutMs` optional positive milliseconds, `ssiMaxNewtonIters >= 1`, `ssiTol > 0`, `ssiMaxTraceSteps >= 1`.

### 4.2 Appearance, Camera, Render & Tuning Records

```haskell
data LineJoin    = JoinMiter | JoinRound | JoinBevel
data LineCap     = CapButt | CapRound | CapSquare
data StrokeStyle = StrokeStyle
  { strokeColor      :: Color
  , strokeWidth      :: Double
  , strokeDash       :: [Double]
  , strokeLineJoin   :: LineJoin
  , strokeLineCap    :: LineCap
  , strokeMiterLimit :: Double
  }
data TransparencyMode = PerFacet | PerSheetGroup | WholeObjectGroup
data ShadingMode      = Faceted | Gouraud
data MeshEdge         = TriangleEdges StrokeStyle | ParameterGrid StrokeStyle
data HiddenStroke     = InScene StrokeStyle | AboveFills StrokeStyle
data SilhouetteSpec   = SilhouetteSpec
  { visibleOutline :: Maybe StrokeStyle
  , hiddenOutline  :: Maybe HiddenStroke
  }
data LineVisibility = HiddenLine | OpaqueOnly
data FogSpec        = LinearFog Color Double Double | ExponentialFog Color Double Double

data MaterialSpec = MaterialSpec
  { matBaseColor      :: Color
  , matBackColor      :: Maybe Color
  , matSpecular       :: Double
  , matShininess      :: Double
  , matCreaseAngleDeg :: Double
  , matCelBands       :: Maybe Int
  , matMeshEdge       :: Maybe MeshEdge
  , matTransparency   :: TransparencyMode
  , matShading        :: ShadingMode
  }

data LightingSpec = LightingSpec
  { lightDir     :: Vec3
  , lightAmbient :: Double
  , lightDiffuse :: Double
  }
data CameraSpec   = CameraSpec
  { camEye             :: Pt3
  , camTarget          :: Pt3
  , camFovDeg          :: Double
  , camOrthoHalfHeight :: Maybe Double
  , camNear            :: Maybe Double
  , camFar             :: Maybe Double
  }
data RenderSpec   = RenderSpec
  { curveVisibility   :: LineVisibility
  , outlineVisibility :: LineVisibility
  , bgColor           :: Maybe Color
  , renderFog         :: Maybe FogSpec
  }
data ViewSpec     = ViewSpec
  { viewCamera   :: CameraSpec
  , viewLighting :: LightingSpec
  , viewRender   :: RenderSpec
  , viewTuning   :: Maybe TuningSpec
  }

-- Exported by MathDraw.Core.Tuning
data TuningSpec = TuningSpec
  { tunHlrRayBias         :: Double
  , tunHlrRayBiasMin      :: Double
  , tunHlrPierceEps       :: Double
  , tunSilOpenRayBias     :: Double
  , tunSilSmoothNormBias  :: Double
  , tunSilSmoothViewBias  :: Double
  , tunSilCornerSplitDeg  :: Double
  , tunSilSimplifyPt      :: Double
  , tunRasterMaxPx        :: Int
  , tunAntiSeamBevelPt    :: Double
  , tunPanelBorderWidthPt :: Double
  , tunVisibilityBudget   :: Word64
  }
```

`TuningSpec` [Core/Tuning.hs](../../../haskell/src/MathDraw/Core/Tuning.hs) · `encTuning` [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs)

#### Field Contracts, Defaults & Tuning Reference (4.2)

- `CameraSpec` uses a right-handed frame with distinct `camEye` and `camTarget`. The near and far defaults are 0.05 and 500 world units. Both depths must be finite with `near < far`. Perspective additionally needs `near > 0` and a vertical `camFovDeg` in `(0,180)`. `camOrthoHalfHeight = Just h` selects orthographic projection with positive, finite half-height in world units. Its near plane may be zero or negative.
- **`LightingSpec`**: `lightDir` is a non-zero world-space directional vector toward the light. `lightAmbient` and `lightDiffuse` are non-negative shading weights.
- **`FogSpec`**: `LinearFog color start end` requires finite `0 <= start < end` (camera-space depth); `ExponentialFog color density start` requires finite `density > 0` and `start >= 0`. Invalid parameters fail with `INVALID_FOG`.
- `matBaseColor` sets base RGB and surface opacity. `matBackColor` can override the back RGB. Both sides use the alpha from `matBaseColor`. Use `matCreaseAngleDeg` in `[0,180]`, nonnegative `matSpecular` and positive `matShininess`. `matCelBands = Just n` with `n >= 2` quantizes diffuse lighting and disables specular highlights.
- For translucent surfaces, `PerFacet` composites each facet separately. `PerSheetGroup` groups front-facing and back-facing contributions separately for each mesh. `WholeObjectGroup` applies opacity once to the object’s front-facing surface.
- **`TuningSpec` defaults & clamping**:
  - `tunHlrRayBias = 0.0025`, `tunHlrRayBiasMin = 0.012`, `tunHlrPierceEps = 1.0e-4`: scene-scaled ray offset and pierce tolerance for HLR.
  - `tunSilOpenRayBias = 0.004`, `tunSilSmoothNormBias = 0.0015`, `tunSilSmoothViewBias = 0.0004`, `tunSilCornerSplitDeg = 41.4`, `tunSilSimplifyPt = 0.35`: silhouette extraction and simplification tolerances (angles in degrees, simplification in `pt`).
  - `tunRasterMaxPx = 420`: maximum dimension in pixels for rasterized helpers; `encTuning` silently clamps values `< 16` up to `16`.
  - `tunAntiSeamBevelPt = 0.18`, `tunPanelBorderWidthPt = 0.5`: anti-seam bevel and panel border stroke widths in `pt`.
  - `tunVisibilityBudget = 536870912` (**bytes**, 512 MiB; wire field `visibility_budget`): per-view visibility workspace limit. `0` grants no workspace. Applies separately to face ordering and coverage computation for PDF, SVG, and `transformBox`. Coverage includes temporary overlap partitions, emitted fragments and their source indices. Exhaustion reports `VISIBILITY_BUDGET_EXCEEDED` (or `PDF_SHADING` for PDF shading). In `MathDraw.Plain`, override via `defaultView { viewTuning = Just (defaultTuning { tunVisibilityBudget = 64 * 1024 * 1024 }) }`.

#### Stroke geometry

[Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) declares `HiddenStroke`. [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs) defines `encHiddenStroke`. Core RPC v15 uses the same MessagePack representation for `hidden_stroke` and `hidden_silhouette_stroke`. Each field contains `nil` or a map with `placement` (`InScene` or `AboveFills`) and `stroke` (the complete `StrokeStyle`).

See `StrokeStyle`, `LineJoin`, `LineCap`, and `AssetFlattenSpec` in [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) and `encStroke` in [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs). Core RPC v15 requires `line_join` (Miter, Round, Bevel), `line_cap` (Butt, Round, Square), and `miter_limit`. CAS uses v2.

- For sharp corners and flat ends use `StrokeStyle (Color 0 0 0 1) 1.35 [] JoinMiter CapButt 20`. Core requires every field.
- Width and dash lengths are finite, nonnegative pt values representable in single precision. An empty list gives a solid stroke. A nonempty list needs a finite positive period. Odd lists repeat twice per period. Zero width gives a native hairline and leaves no stroke ink in path assets.
- `ClosePath` joins the seam. Open ends, individual mesh edges and each dash use caps. Butt extends zero along the tangent. Round and Square extend half the width. Vertices and control points stay fixed. Fill and stroke have independent alpha.
- The dimensionless limit must be finite, representable and at least 1. Only `JoinMiter` uses it. If the required ratio `1 / sin(θ/2)` for interior angle θ exceeds the limit, that corner becomes a bevel. Explicit dash expansion on curves with changing vertex colors has a budget of 2,000,000 pattern intervals per panel. Exceeding it fails rendering.
- `AssetFlattenSpec 10` controls curve flattening steps. The pen specifies the miter limit. Ordinary vector assets use the bounds of their outlines. Imported PDF pages keep page bounds. Flattening introduces its own approximation error.

The example defines its own `strokeAssets` function using only `import MathDraw.Core`. Both constructors apply the same pen to a mathematical polyline and its SVG counterpart.

```haskell
strokeAssets :: Draw (Asset2D, Asset2D)
strokeAssets = do
  let pen = StrokeStyle (Color 0 0 0 1) 1.35 [] JoinMiter CapButt 20
      cmds = [MoveTo (0, 0), LineTo (30, 20), LineTo (60, 0)]
  a <- assetPath [Path2DItem cmds Nothing FillNonZero (Just pen)]
  b <- assetSvgPath (AssetFlattenSpec 10) "M 0 20 L 30 0 L 60 20" Nothing (Just pen)
  pure (a, b)
```

### 4.3 2D Assets, UV Wrapping, Scene Nodes & Annotations

```haskell
data AssetImportKind = AssetAuto | AssetSvg | AssetImage
data FormulaBackend  = FormulaLaTeX | FormulaTypst
data PixelFormat     = RGB8 | RGBA8
data PixelSpec       = PixelSpec
  { pixelWidth       :: Int
  , pixelHeight      :: Int
  , pixelFormat      :: PixelFormat
  , pixelInterpolate :: Bool
  }
data AssetFlattenSpec = AssetFlattenSpec { flattenCurveSteps :: Int }
data FontSource       = BundledFont | FontFile FilePath

data FontSpec = FontSpec
  { fontSource     :: FontSource
  , fontFaceIndex  :: Int
  , fontVariations :: [(String, Double)]
  }

data TextDirection = LeftToRight | RightToLeft

data ShapingSpec = ShapingSpec
  { shapeFeatures  :: [(String, Int)]
  , shapeLanguage  :: Maybe String
  , shapeScript    :: Maybe String
  , shapeDirection :: Maybe TextDirection
  }

data TextSpec = TextSpec
  { textFont    :: FontSpec
  , textShaping :: ShapingSpec
  , textSizePt  :: Double
  }

data TextMetrics = TextMetrics
  { textAdvancePt :: Pt2
  , inkBounds     :: Maybe (Double, Double, Double, Double)
  , ascentPt      :: Double
  , descentPt     :: Double
  , lineGapPt     :: Double
  , baselinePt    :: Pt2
  }

type GlyphId        = Int
newtype TextMapping = TextMapping String
-- GlyphRun is opaque

data TextAlign = AlignLeft | AlignCenter | AlignRight

data WrapAlgorithm = WrapOptimalFit | WrapFirstFit

data ParagraphSpec = ParagraphSpec
  { paraMaxWidthPt       :: Double
  , paraAlign            :: TextAlign
  , paraLineHeightFactor :: Double
  , paraParagraphGapPt   :: Double
  , paraAlgorithm        :: WrapAlgorithm
  , paraHyphenation      :: Bool
  }

data ParagraphMetrics = ParagraphMetrics
  { paraWidthPt        :: Double
  , paraHeightPt       :: Double
  , paraInk            :: Maybe (Double, Double, Double, Double)
  , paraFirstBaselineY :: Double
  , paraLastBaselineY  :: Double
  , paraLineCount      :: Int
  }

data WrappedLine = WrappedLine
  { wrappedLineRun       :: GlyphRun
  , wrappedLineOrigin    :: Pt2
  , wrappedLineByteRange :: (Int, Int)
  }

data WrappedText = WrappedText
  { wrappedMetrics :: ParagraphMetrics
  , wrappedLines   :: [WrappedLine]
  }

data GlyphTransform = GlyphTransform Double Double Double Double

data PositionedGlyph = PositionedGlyph
  { glyphId        :: GlyphId
  , glyphOriginPt  :: Pt2
  , glyphAdvancePt :: Pt2
  , glyphTransform :: GlyphTransform
  , glyphOffsetPt  :: Pt2
  , glyphCluster   :: Maybe (Int, Int)
  , glyphFontId    :: Maybe [Word8]
  }

data PositionedRunSpec = PositionedRunSpec
  { runFont      :: FontSpec
  , runSizePt    :: Double
  , runAdvancePt :: Pt2
  , runTextMap   :: Maybe TextMapping
  }

data PdfTextMode = PdfOutlines | PdfPreferEmbedded | PdfRequireEmbedded

data PdfSpec = PdfSpec
  { pdfTextMode  :: PdfTextMode
  , pdfTexLabels :: Maybe [TexLabel]
  }

data PdfFont = PdfFont
  { pdfFontInstance   :: String
  , pdfSubsetName     :: String
  , pdfSubsetGlyphs   :: Int
  , pdfSubsetBytes    :: Int
  , pdfFontFormat     :: String
  , pdfFontPermission :: String
  }

data PdfOccurrence = PdfOccurrence
  { pdfPanelIndex :: Int
  , pdfLayerIndex :: Int
  , pdfStampIndex :: Int
  , pdfInstance   :: String
  , pdfGlyphCount :: Int
  , pdfHasMapping :: Bool
  , pdfIsEmbedded :: Bool
  , pdfFallback   :: Maybe String
  }

data PdfReport = PdfReport
  { pdfFonts          :: [PdfFont]
  , pdfOccurrences    :: [PdfOccurrence]
  , pdfEmbeddedGlyphs :: Int
  , pdfOutlinedGlyphs :: Int
  , pdfMappedGlyphs   :: Int
  , pdfUnmappedGlyphs :: Int
  , pdfTexWritten     :: Bool
  }

data CoordMode
  = CoordF32Planar
  | CoordI32PlanarDelta

data PlaybackMode
  = PlaybackOnce
  | PlaybackLoop
  | PlaybackPingPong

data ExportPolicy
  = PolicyVectorOnly
  | PolicyPreserveAssets

data MdvaSpec = MdvaSpec
  { mdvaFpsNum          :: Int
  , mdvaFpsDen          :: Int
  , mdvaCoordMode       :: CoordMode
  , mdvaCoordScale      :: Double
  , mdvaPlaybackMode    :: PlaybackMode
  , mdvaExportPolicy    :: ExportPolicy
  , mdvaBackground      :: Color
  , mdvaGopSize         :: Int
  , mdvaPredictivePaths :: Bool
  }

data RdoProfile = RdoProfile
  { rdoMaxErrPt :: Double
  , rdoQpPt     :: Double
  , rdoLambda   :: Double
  }

data ScalarChannel
  = ChannelAutoPca Double
  | ChannelLuminance
  | ChannelHue

data IsoBandSpec = IsoBandSpec
  { isoBands      :: Int
  , isoGamma      :: Double
  , isoChannel    :: ScalarChannel
  , isoMinAreaPt2 :: Double
  , isoRdo        :: RdoProfile
  }

data ContourSpec = ContourSpec
  { clLevels   :: Int
  , clGamma    :: Double
  , clChannel  :: ScalarChannel
  , clStroke   :: StrokeStyle
  , clBaseFill :: Maybe Color
  , clRdo      :: Maybe RdoProfile
  }

data SvgSpec = SvgSpec { svgMeshErrorPt :: Double, svgColorError :: Int }
defaultSvgSpec :: SvgSpec
defaultSvgSpec = SvgSpec 0 0

data SourceNode = MeshAt Int | CurveAt Int | WrappedAt Int | LabelAt Int
                | MarkerAt Int | OverlayAt Int | PanelRoot
data PaintRole = SurfaceRole | OutlineRole | EdgeRole | CurveRole | MarkerRole
               | DecalRole | LabelRole | OverlayRole | BackgroundRole | FrameRole
data PaintForm = MeshForm | StrokeForm | FillForm | BandForm | StampForm | RasterForm
data PenClass  = NoPen | VisiblePen | InScenePen | AboveFillsPen
data Endpoint  = NaturalEnd | ClosedEnd | ClippedEnd | OccludedEnd | ArrowEnd | JoinEnd
data Edit      = Keep | Replace [Path2DItem]

data AnimReport = AnimReport
  { animWidthPt                   :: Double
  , animHeightPt                  :: Double
  , animFrameCount                :: Int
  , animFpsNum                    :: Int
  , animFpsDen                    :: Int
  , animCoordMode                 :: CoordMode
  , animCoordScale                :: Double
  , animPlaybackMode              :: PlaybackMode
  , animExportPolicy              :: ExportPolicy
  , animTotalCompressedFrameBytes :: Word64
  , animTotalRawFrameBytes        :: Word64
  , animTotalFileBytes            :: Word64
  , animHeaviestFrameIdx          :: Int
  , animHeaviestFrameCompBytes    :: Int
  , animUniqueStyles              :: Int
  , animUniqueRasters             :: Int
  , animRasterSources             :: [String]
  , animWarnings                  :: [String]
  }

data PathCmd
  = MoveTo Pt2 | LineTo Pt2 | CubicTo Pt2 Pt2 Pt2 | QuadTo Pt2 Pt2
  | ArcTo Double Double Double Bool Bool Pt2 | ClosePath
data Path2DItem     = Path2DItem
  { pathCmds     :: [PathCmd]
  , pathFill     :: Maybe Color
  , pathFillRule :: FillRule
  , pathStroke   :: Maybe StrokeStyle
  }
data StampedAsset2D = StampedAsset2D
  { stampXPt      :: Double
  , stampYPt      :: Double
  , stampWidthPt  :: Double
  , stampHeightPt :: Double
  , stampAsset    :: Asset2D
  , stampColor    :: Maybe Color
  }
data OverlayNode
  = OverlayPath Path2DItem
  | OverlayStamp StampedAsset2D
  | OverlayGroup Overlay2DLayer

data Overlay2DLayer = Overlay2DLayer
  { overlayClip     :: Maybe [PathCmd]
  , overlayClipRule :: FillRule
  , overlayOpacity  :: Double
  , overlayNodes    :: [OverlayNode]
  }

data UVRect     = UVRect Double Double Double Double
data WrapSpec   = WrapSpec { wrapLift :: Double, wrapSubdivMax :: Double }
data WrapSource = WrapPolygon [Pt2] Color | WrapAsset Asset2D | WrapRegion Region2 Color
data WrapBack   = HideBack | ShowBack | FadeBack Double
data WrapStyle  = WrapStyle { wrapOpacity :: Double, wrapTint :: Maybe Color, wrapBack :: WrapBack }
data UVItem     = UVCurve CurveNode | UVDecal Wrapped3D
data UVView     = UVView { uvViewSpec :: ViewSpec, uvViewport :: Viewport, uvScene :: Scene3D }

data Curve3D    = Curve3D { curvePoints :: [Pt3], curveTangents :: [Vec3] }
data ConeAlign  = ConeAlignChord | ConeAlignBaseTangent
data MarkerKind = ScreenMarker Asset2D Double Double (Maybe Color)
                 | ArrowMarker Asset2D Double Double Color
                 | ConeMarker3D Double Double Color ConeAlign
data CurveMarker = CurveMarker { markerPos :: Double, markerKind :: MarkerKind }
data Label3D     = Label3D
  { labelAnchor   :: Pt3
  , labelOffsetPt :: Pt2
  , labelAsset    :: Asset2D
  , labelWidthPt  :: Double
  , labelHeightPt :: Double
  , labelColor    :: Maybe Color
  }
data Marker3D    = Marker3D
  { marker3dPos       :: Pt3
  , marker3dAsset     :: Asset2D
  , marker3dWidthPt   :: Double
  , marker3dHeightPt  :: Double
  , marker3dColor     :: Maybe Color
  , marker3dDepthTest :: Bool
  }
data TexLabel    = TexLabel Int Pt2 String

data MeshNode  = MeshNode
  { nodeMesh       :: Mesh3D
  , nodeTransform  :: Mat4
  , nodeMaterial   :: MaterialSpec
  , nodeSilhouette :: SilhouetteSpec
  }
data CurveNode = CurveNode
  { curveGeometry :: Curve3D
  , curveVisible  :: StrokeStyle
  , curveHidden   :: Maybe HiddenStroke
  , curveColors   :: Maybe [Color]
  , curveMarkers  :: [CurveMarker]
  }
data Scene3D   = Scene3D
  { sceneMeshes     :: [MeshNode]
  , sceneCurves     :: [CurveNode]
  , sceneWrapped    :: [Wrapped3D]
  , sceneLabels     :: [Label3D]
  , sceneMarkers3d  :: [Marker3D]
  , sceneOverlays2d :: [Overlay2DLayer]
  }
```
#### Field Contracts & Semantics (4.3)

- **`PathCmd.ArcTo rx ry rotDeg largeArc sweep endPt`**: SVG-style elliptical arc in mathematical Y-up coordinates (`rx`, `ry` radii in `pt`, `rotDeg` x-axis rotation in degrees, `largeArc` and `sweep` flags, target `endPt`).
- `UVRect u0 u1 v0 v1` needs finite bounds with `u0 /= u1` and `v0 /= v1`. `wrapLift` is a finite normal offset in world units. `wrapSubdivMax` is a finite positive subdivision setting. Invalid parameters return `INVALID_WRAP`. `wrapOpacity`, tint alpha and `FadeBack` alpha are in `[0,1]`. `HideBack` and `ShowBack` hide or retain the back side.
- `ConeMarker3D radius len color align` takes a radius and length in world units. `ConeAlignChord` pins the tip to the requested point. `ConeAlignBaseTangent` keeps the length and follows the polyline tangent at the base. On a bend, the latter can move the tip off the curve.
- **`Label3D` vs `Marker3D` vs `StampedAsset2D`**: `Label3D` anchors the asset's bottom-left `(0, 0)` at `project(labelAnchor) + labelOffsetPt` (always drawn above 3D fills). `Marker3D` centers the asset at `project(marker3dPos)` and participates in 3D depth testing when `marker3dDepthTest = True`. `StampedAsset2D` places an asset at explicit 2D panel coordinates `(stampXPt, stampYPt)` in `pt` with dimensions `(stampWidthPt, stampHeightPt)`.
- Supply a positive frame count and positive `mdvaFpsNum` and `mdvaFpsDen` values. After reduction the denominator may not exceed 10,000. `CoordI32PlanarDelta` requires a positive finite `mdvaCoordScale` in ticks per bp. `CoordF32Planar` uses floating-point coordinates. `mdvaGopSize` of 0 or 1 selects per-frame compression. Larger values group multiple frames. `mdvaPredictivePaths` enables predictive path coding.
- `PolicyVectorOnly` rejects visible raster assets. `PolicyPreserveAssets` retains existing images and lists them in `AnimReport`.
- **`MeshNodeId` lifetime**: Opaque node IDs returned by `preparedMeshNodes` are valid only for the `PreparedScene` from which they were obtained; passing an ID from a different or released `PreparedScene` fails.

For field isosurfaces, `EMPTY_ISOSURFACE` means the sampled extraction generated no candidate facets, not mathematical proof of emptiness. `DEGENERATE_ISOSURFACE` means generated candidates all failed the local scale-relative area test. In a 2D ambiguous cell, the asymptotic decider uses diagonal products of level-adjusted values; an exact saddle tie preserves the two sectors with point contact.
