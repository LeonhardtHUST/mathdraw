# MathDraw Core Primitives Reference (Core / Protocol v14)

> 中文版：[`PRIMITIVES.md`](../zh-CN/PRIMITIVES.md)

`MathDraw.Core` is a TeX-style irreducible microkernel for pure-vector 3D mathematical graphics, paired with `mathdraw-daemon` over Unix Domain Socket MessagePack RPC (Protocol v14).

## 1. Architecture & Module Surface

Four Haskell2010 modules (zero `LANGUAGE` pragmas) are exposed by the `mathdraw` library:

- `MathDraw.Core`: The complete irreducible primitive set (the `Draw` operations listed below + 4 pure 2D box layout primitives + core types and accessors). Zero defaults (`default*`), zero presets, zero syntax sugar, and zero upward dependencies.
- `MathDraw.Core.Tuning`: Expert numerical tolerances and fitting controls (`TuningSpec`, attached optionally via `ViewSpec.viewTuning`).
- `MathDraw.Core.Dual`: Standalone pure first-order forward-mode dual numbers (`Dual`, `constD`, `evalWithDeriv`, `evalSurfaceWithNormal`) for analytic derivatives and surface normals. It is intentionally not re-exported by `MathDraw.Core`; users import `MathDraw.Core.Dual` directly or via `MathDraw.Plain`.
- `MathDraw.Plain`: Single-file `plain.tex`-style format layer built directly on `MathDraw.Core` (see [`PLAIN.md`](PLAIN.md)), independent of any future `MathDraw.Std` format.

See the [Plain/Core symbol index](../../dev/SYMBOLS.md) for helpers such as `meshNode` and `rgb`. The Haskell list includes `drawError` and `withScope`, which produce `Draw` actions. It lists `runMathDraw` separately as the session runner, since it returns `IO`. Pure constructors, accessors, and box combinators are listed separately. The RPC list includes wire lifecycle requests and groups the three basic solids under `RegisterPrimitive`.

### Evaluation Model

- `Draw` actions execute requests against `mathdraw-daemon` immediately. Local behavior includes:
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
| `Mesh3D` | Opaque remote handle to an oriented triangle mesh (`TriMesh3D`) |
| `Curve3D` | Pure 3D polyline points with optional analytical tangent vectors |
| `Asset2D` / `PdfDoc` | Vector, raster or text asset handle with cached dimensions / multi-page PDF handle |
| `GlyphRun` | Single glyph run with cached metrics for measurement, outline queries and repeated stamps |
| `Wrapped3D` | Surface-bound 3D decal handle attached to a `SurfaceInstance` with `ChartDomain` |
| `Scene3D` | Pure associative node list (`Monoid` = list concatenation), decoupled from camera and lighting |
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

- `Mat4` is a 16-element column-major affine matrix. The Haskell client checks matrix length for mesh operations, scene nodes, and prepared-frame updates. The daemon validates affine and invertibility constraints as required by the operation. Frame updates also require a rigid rotation and translation.

### Forward-mode automatic differentiation

`MathDraw.Core.Dual` exports these types and functions. `MathDraw.Plain` re-exports them. `Dual` stores the value and first derivative in that order. `constD` lifts a constant with zero derivative. `evalSurfaceWithNormal` returns the point and the cross product of the two partial derivatives. Normalize that vector when a unit normal is required.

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
withSession :: FilePath -> (Session -> IO (Either DrawError a)) -> IO (Either DrawError a)
runInSession :: Session -> Draw a -> IO (Either DrawError a)
runMathDraw :: FilePath -> Draw a -> IO (Either DrawError a)
withScope   :: ScopeExit a -> Draw a -> Draw a
drawError   :: DrawError -> Draw a

data ScopeExit a = ReleaseAll | TransferToParent (a -> [ResourceRef])
boxResources     :: Box2D -> [ResourceRef]
meshResource     :: Mesh3D -> ResourceRef
regionResource   :: Region2 -> ResourceRef
assetResource    :: Asset2D -> ResourceRef
pdfDocResource   :: PdfDoc -> ResourceRef
glyphRunResource :: GlyphRun -> ResourceRef
wrappedResource  :: Wrapped3D -> ResourceRef
preparedResource :: PreparedScene -> ResourceRef
```

- `runMathDraw` connects to the Unix socket and performs the Protocol v14 handshake. On session exit it attempts `EndSession` and closes the connection. Connection failures can raise an I/O exception.
- `withScope` brackets a lexical resource scope. `ReleaseAll` releases its references. `TransferToParent` selects references from the successful result and atomically transfers them one level outward. Invalid or expired references fail with `INVALID_HANDLE` even if the payload still resides in the LRU.
- `boxResources` extracts panel references from a layout tree. For example, `withScope (TransferToParent boxResources) buildFigure` lets the caller export the resulting box. `meshResource`, `regionResource`, `assetResource`, `pdfDocResource`, `glyphRunResource` (Section 2.5), `wrappedResource`, and `preparedResource` are pure reference accessors.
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
- `meshRevolve opts profileRz angleRange uSegs` revolves a `(r, z)` profile around the Z axis. Set `revolveCapEnds = True` (default `False`) to cap the start and end meridian cross-sections of a non-full-turn revolution of a closed, simple, positive-area profile (full turns do not duplicate caps; open, self-intersecting, zero-area, or unclamped multi-turn capped requests fail explicitly).
- Vector assets (LaTeX/Typst formulas, text glyphs, SVG) are converted to `Region2` via `regionFromAsset` before optional 2D booleans or `meshExtrude` extrusion.
- `meshParamSurface` sends the points and normals on each request. The daemon can reuse a registered mesh by content. Reuse the returned handle within the session to avoid resending the arrays.

#### Capability Matrix

| Constructor | `SurfaceInstance` / `ChartDomain` | `ParameterGrid` Edges | Watertight for `meshBool` |
| --- | --- | --- | --- |
| `meshCylinder` / `meshCone` | Yes (side wall) | Yes | When `cylCapped` or `coneCapped` is `True` for the respective solid |
| `meshSphere` | Yes | Yes | Yes |
| `meshParamSurface` | Yes | Yes | When topologically closed without self-intersection |
| `meshRevolve` | Yes | Yes | When full-turn closed profile or axis-closed |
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
- Per-vertex colors (`meshSetVertexColors`) and per-instance colors (`meshInstanced`) use sRGB `(r, g, b)` triples without per-vertex alpha; surface opacity is controlled by `MaterialSpec.matBaseColor`. `meshSetVertexColors` returns `VERTEX_COLOR_LENGTH_MISMATCH` if the list length does not equal the mesh vertex count.
- `meshSplit spec (PlaneCutter plane opts) target` interprets `plane` as `(a,b,c,d)` for `a*x + b*y + c*z + d = 0`. The two results keep the nonpositive and nonnegative sides respectively. `planeCutEps` must be finite and positive and specifies a world-space distance after normalizing the plane. LightCut bounds the effective distance using the mesh scale. Use `SolverLightCut` for open targets or uncapped cuts. Capping requires closed section loops. `SolverManifold` requires a watertight target, caps the section, and accepts the default plane tolerance only. `SolverAuto` uses LightCut for plane cutters and Manifold for mesh or implicit cutters.
- Seam refinement commits only after paired validation and may retain the original cut if the staged seam fails coverage, orientation, or contact checks. Outline fitting uses verified curved intersections. Locked and discrete edges stay linear. See [architecture](../../dev/ARCHITECTURE.md#kernel-conventions).
- `meshSplit spec (MeshCutter cutter) target` splits a closed watertight `target` by a closed watertight `cutter` via `Manifold::split`, returning `SplitResult` with `splitPositive = target ∩ cutter` (inside) and `splitNegative = target \ cutter` (outside), with paired zero-crack shared seam refinement.
- `meshSplit spec (ImplicitCutter eq opts) target` builds a padded closed half-space `{ f(x, y, z) >= level }` via `Manifold::level_set_with_tolerance` and splits a watertight `target` into `splitPositive` (`f >= level`) and `splitNegative` (`f <= level`), with normalized-residual seam projection and paired zero-crack boundary transactions.
- `meshProject plane Nothing m` performs orthographic projection; `meshProject plane (Just dir) m` performs oblique projection.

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
- `Field3Spec` counts samples including endpoints, at least two per axis and at most 16,777,216 total. Pack little-endian f64 values with X varying fastest and Z slowest. `FieldOpen` extracts the isosurface. `FieldCapBox` adds box caps. Above 4,000,000 triangles including caps, extraction fails with `MESH_BUDGET_EXCEEDED`. Implicit projection uses 0–4 box-constrained Newton steps (with one-ring face-flip rollback) only in open mode.
- Distances use mesh units, negative inside and positive zero within surface tolerance. `SdfPseudonormal` enforces a locally watertight mesh and rejects open meshes with `OPEN_MESH_SDF` (without checking global self-intersections). `SdfWindingNumber` uses the generalized winding-number threshold 0.5: it does not require watertightness, is exact on closed embedded manifolds, remains well-defined on self-intersecting meshes, and degrades smoothly on open meshes (only empty meshes fail with `EMPTY_MESH`). See [GenusMorphAnim.hs](../../../examples/plain/haskell/GenusMorphAnim.hs).

### 2.4 Spatial Intersections & Queries

```haskell
intersectSurfaces     :: SsiSpec -> ImplicitEq -> ImplicitEq -> Draw SsiResult
intersectCurveSurface :: Curve3D -> Mesh3D -> Draw [Pt3]
meshBounds            :: Mesh3D -> Draw (Pt3, Pt3)
projectPoint          :: CameraSpec -> Viewport -> Pt3 -> Draw (Maybe Pt2)
measureScene          :: CameraSpec -> Viewport -> Scene3D -> Draw (Maybe SceneMeasure)
```

- SSI accepts grid resolution 1–128 and positive millisecond timeouts. Symbolic success requires exact or candidates_only, numerical fallback requires nil. Missing or inconsistent fields fail decoding.
- `intersectSurfaces` returns `SsiResult { ssiBranches, ssiSingularities, ssiBackend, ssiCompleteness }`, invoking the CAS backend to anchor singularities. `ssiBackend` reports either `SsiSymbolic <backendIdentity>` or `SsiNumericalFallback <reason>` when CAS solving fails or times out. Set `SsiSpec.ssiRequireSymbolic = True` to fail immediately with `SSI_SYMBOLIC_UNAVAILABLE` instead of falling back to pure numerical SSI.
- Numerical fallback traces regular curves and can return an empty result for an isolated contact. Request symbolic support when singularities matter and check the reported completeness. A near-tangent branch below the resolution set by the tolerance may be missed.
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

assetSizePt            :: Asset2D -> (Double, Double)
pdfDocPageCount        :: PdfDoc -> Int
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

### 2.7 Pure Scene Assembly, View Configuration & 2D Box Layout (4 Pure Box Ops)

```haskell
hcat   :: [Box2D] -> Box2D
vcat   :: [Box2D] -> Box2D
strutX :: Double -> Box2D
strutY :: Double -> Box2D
```

- `Scene3D` carries only geometric nodes (`sceneMeshes`, `sceneCurves`, `sceneWrapped`, `sceneLabels`, `sceneMarkers3d`, `sceneOverlays2d`) with associative `Semigroup`/`Monoid` list concatenation.
- `MeshNode` uses `nodeMesh`, `nodeTransform`, `nodeMaterial`, `nodeSilhouette`.
  - `MaterialSpec` supports `matBackColor :: Maybe Color` (distinct back-face tint) and `matMeshEdge :: Maybe MeshEdge` (`TriangleEdges StrokeStyle | ParameterGrid StrokeStyle`).
  - `SilhouetteSpec` controls `visibleOutline` and `hiddenOutline`.
- `CurveNode` uses `curveGeometry :: Curve3D`, `curveVisible`, `curveHidden`, `curveColors`, `curveMarkers`.
  - `CurveMarker.markerPos` is the **normalized arc-length fraction** along the polyline, clamped to `[0.0, 1.0]`.
  - `ArrowMarker asset w h col` assumes the 2D `Asset2D` points along **`+X`** by default and rotates it in screen space to align with the projected 2D curve tangent at `markerPos`. `ConeMarker3D` places the 3D cone base center on the curve pointing along local `+Z` aligned to the 3D tangent (at the start endpoint `markerPos <= eps`, it reverses direction and trims the shaft).
- `curveHidden` and `hiddenOutline` independently take a `Maybe HiddenStroke`. Use `Nothing` to omit hidden segments. The default `HiddenLine` for curves counts translucent and opaque blockers. The default `OpaqueOnly` for external outlines counts opaque blockers. Outlines always test their own surface.
  - `Just (InScene pen)` draws the hidden segment before its nearest covering fills in paint order. Each translucent layer composites once. Opaque cover hides the segment completely.
  - `Just (AboveFills pen)` draws hidden segments after the 3D fills. Visible segments retain their own style. Later 2D annotations still draw over the line.
  - Both placements preserve the hidden pen’s opacity, width and dash lengths in pt. When `curveColors` is set, interpolated vertex colors replace the pen’s RGB components. Dash phase continues along the projected curve.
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

- `Label3D` places an `Asset2D` billboard anchored in 3D space: the asset's **bottom-left corner `(0, 0)`** is placed at `project(labelAnchor) + labelOffsetPt` in PostScript `pt` coordinates (`+X` right, `+Y` up). By contrast, `TexLabel` in `shipoutPdf` emits a `.pdf_tex` sidecar overlay for external LaTeX compilation.
- `shipoutSvg path defaultSvgSpec panel` uses 0.01 pt mesh coordinates, 0.0001 pt details and mean RGB8 colour per source triangle. `svgMeshErrorPt` bounds extra mesh displacement in pt (finite and nonnegative). `svgColorError` bounds each RGB8 component change (integer 0 to 255). Both default to zero. Invalid input raises `INVALID_SVG_SPEC`. Glyph outlines are reused and bitmaps remain images. See [SVG output](../../dev/SVG.md).
- `shipoutGlb` exports `sceneMeshes` only, applying `nodeTransform` to the exported mesh positions and normals (2D overlays, curves, and labels are not exported to `.glb`).
- `transformBox` preserves layout and paint order. `stackBoxes` stacks a nonempty list of equal-sized single panels in paint order.
- Animation IDs are `Data.Word.Word64`. Finish or abort on the creating session. Workers can submit zero-based frames. Limit outstanding out-of-order frames. `mdvaGopSize > 1` selects group compression for multi-frame exports. `mdvaPredictivePaths` enables predictive path coding. See [Core/Scene.hs](../../../haskell/src/MathDraw/Core/Scene.hs).
- `shipoutMdva path spec frameCount frameAt` streams a pure-vector MDVA v1.1 binary animation (`frameCount >= 1`, positive `mdvaFpsNum`/`mdvaFpsDen`). Each frame callback `frameAt k` (`0 <= k < frameCount`) runs inside an isolated `withScope ReleaseAll` so temporary frame panels are reclaimed immediately after `PushAnimFrame`. Publishing is atomic via a temporary file: any mid-stream error or disconnect triggers `AbortAnim` and preserves any pre-existing target file. Pair the `.mdva` output with `mathdraw wrap-html <IN.mdva> <OUT.html> [--title TITLE]` to package a self-contained HTML Canvas player.
- With per-frame compression, `shipoutMdva` can select reference-frame deltas and indexed mesh edges while preserving the selected coordinate precision and draw order. The standalone HTML embeds the MDVA bytes in Base122. Compressed frames require a browser with native `DecompressionStream("deflate-raw")`. The player checks decompressed lengths and frame CRCs.
- MDVA preserves distinct per-vertex colours for `Gouraud` as straight sRGB RGBA8. The HTML player interpolates these colours inside triangles. `meshPolyhedron` constructs face normals, so adjacent faces can still differ in brightness. For continuous lighting, supply smooth normals via `meshParamSurface`.


### Selecting and editing projected content

[Core/Transform.hs](../../../haskell/src/MathDraw/Core/Transform.hs) declares `transformBox`, `Selection`, `BoxTransform`, `PaintView`, `BandView`, `Edit` and the operations below. [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) declares `SvgSpec`, `defaultSvgSpec`, `RdoProfile`, `IsoBandSpec`, `ContourSpec` and `ScalarChannel`. [Core/Scene.hs](../../../haskell/src/MathDraw/Core/Scene.hs) declares `shipoutSvg` and `stackBoxes`. Import these from `MathDraw.Core`.

```haskell
allOf, anyOf :: [Selection] -> Selection
exceptFor :: Selection -> Selection
atPanel, atStack, atChild :: [Int] -> Selection
fromNode :: SourceNode -> Selection
roles :: [PaintRole] -> Selection
formIs :: PaintForm -> Selection
visiblePen, hiddenPen, hiddenInScene, hiddenAboveFills :: Selection

keepOnly :: Selection -> BoxTransform
makeBands :: Selection -> IsoBandSpec -> BoxTransform
makeContours :: Selection -> ContourSpec -> BoxTransform
simplifyPaths :: Selection -> RdoProfile -> BoxTransform
rewrite :: Selection -> (PaintView -> Either DrawError Edit) -> BoxTransform
withTransformBudget :: Word64 -> BoxTransform -> BoxTransform

viewSource :: PaintView -> SourceNode
viewRole :: PaintView -> PaintRole
viewForm :: PaintView -> PaintForm
viewPen :: PaintView -> PenClass
viewPanel, viewStack, viewChild, viewDerived :: PaintView -> [Int]
viewStrokeId :: PaintView -> Word64
viewArc :: PaintView -> (Double, Double)
viewPhase :: PaintView -> Double
viewStart, viewEnd :: PaintView -> Endpoint
viewPath :: PaintView -> Maybe Path2DItem
viewBand :: PaintView -> Maybe BandView
bandLevel, bandLevels :: BandView -> Int
bandRange :: BandView -> (Double, Double)
bandColor :: BandView -> Color
bandFillRule :: BandView -> FillRule
bandRegions :: BandView -> [ProfileRegion]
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
  - **Multi-`MoveTo` brush convention**: When a custom brush replaces one stroke with multiple independent strokes, return **multiple `Path2DItem` values** in `Replace [...]` rather than packing multiple `MoveTo` subpaths into a single `Path2DItem`. In `mathdraw-export`, `samples()` and `motion()` sum projected arc length across all subpaths in one `Path2DItem` (including pen-up jumps between `MoveTo` subpaths), which produces a conservative clipping envelope rather than a clipping defect; splitting independent strokes into separate `Path2DItem` entries keeps the arc-length estimate and clip envelope tight.
- `withTransformBudget` takes bytes. The smallest limit applies, including the daemon's `--max-transform-mb` (512 MiB by default). Zero allows no workspace. Exhaustion reports `TRANSFORM_BUDGET_EXCEEDED`. A separate visibility budget applies per view. `TransformBox` submits the program with `Start`, returns `Items` only for nonempty brush batches and accepts one `Resume` per batch. `Done` publishes the layout. Each message is limited to 256 MiB.

### Text runs and PDF policy

The public facade is `haskell/src/MathDraw/Core.hs`. See `Core/Text.hs` for run operations, `Core/Types.hs` for records and `Core/Scene.hs` for export. The [executable proof](../../../scripts/text_audit/TextProof.hs) transfers a panel across a scope. The [multiline example](../../../haskell/test/TextSpec.hs) preserves blank lines and trailing breaks.

- `shapeText` uses bundled Liberation Sans or a file, a zero-based collection face and design-space axes. A run has one direction. Empty features preserve standard kerning and ligatures. Language, four-letter script and direction are optional. Missing glyphs, control characters, line breaks, invalid faces and unknown axes fail explicitly. There is no automatic font fallback. Limits are 65,536 characters and 65,536 glyphs per run, 256 KiB of UTF-8 and 64 MiB per font file.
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
- `regionFromPath rule flatten cmds` flattens `CubicTo`/`QuadTo`/`ArcTo` to polylines, implicitly closes open subpaths, and regularizes overlaps/self-intersections under `FillNonZero` or `FillEvenOdd`.
- `regionFromAsset heightWorld asset` extracts all filled vector contours of a vector `Asset2D` scaled to `heightWorld` (preserving holes and multi-island glyphs); raster assets return `INVALID_ASSET`.
- `regionFromField spec level valuesLe` extracts the closed regularized sublevel set `f(x, y) <= level` from a row-major little-endian `f64` grid (`cols * rows * 8` bytes, max `128 MiB`) using Marching Squares with bilinear saddle disambiguation, domain boundary closure, and `NaN` exclusion.
- `regionBool op a b` computes exact `RegionUnion`, `RegionIntersect`, `RegionDifference`, or `RegionXor` in local-origin coordinates to preserve precision under large translations.
- `regionComponents` returns canonical `[ProfileRegion]` components; `regionSign` batch-classifies 2D query points as `PtInside`, `PtBoundary`, or `PtOutside`; `regionSignedDistance` returns exact signed Euclidean distances (negative inside, zero on boundary, positive outside) via a 2D BVH.

### Canonical `colorFunction` Composition Patterns (3D / 2D / 1D)

`MathDraw.Core` does not introduce a separate `ColorFunction` primitive; user-defined color functions are evaluated in Haskell and composed onto existing primitives:

| Dimension | Type 4 Gouraud (Pure-Vector Gradient) | Raster (`assetPixels` Interpolated) | Vector Boundary Clipping |
| :--- | :--- | :--- | :--- |
| **3D Surfaces / Solids** | **Supported**: `meshSetVertexColors` + `MaterialSpec.matShading = Gouraud` (PDF `/ShadingType 4`) | **Supported**: `assetPixels` + `wrapOnto` surface decal mapping | **Both**: Type 4 uses `clip_contour` + `W* n`; decals use `ProjectedRaster2D` exact `clip_rings` (including 3D occlusion clipping) |
| **2D Regions** | **Regular domains supported** ($z = 0$ `meshParamSurface` + `meshSetVertexColors` + `Gouraud` + ortho top-down camera, e.g. `09-gouraud-300-512`); **arbitrary holed `Region2` not directly supported** (`meshRegion` ear-clips boundary rings without interior Steiner vertices) | **Fully supported**: `assetPixels` (`pixelInterpolate = True`, PDF `/Subtype /Image` + `/Interpolate true`, SVG `<image>` + `<clipPath>`) inside `Overlay2DLayer` (e.g. `Region2Demo` Panel 2) | **Both**: Type 4 uses `clip_contour`; raster uses `overlayClip` with exact `regionComponents` vector paths |
| **1D Curves (2D & 3D)** | Not needed (100% pure-vector segmented strokes) | Not needed (3D uses `CurveNode.curveColors`; 2D uses segmented `Path2DItem` strokes) | **Supported**: 2D curves respect `overlayClip`; 3D curves use exact HLR occlusion clipping |

For Gouraud export the writer selects batches from the visible geometry and keeps the silhouette and holes in vector clips. Multi-colour layers apply the outer clip to a single Form XObject. [PDF Type 4 export and verification](../../dev/PDF_TYPE4.md)

- **Known boundary**: The only uncovered combination is interior continuous `colorFunction` shading on an **arbitrary holed `Region2`** under a strict **"zero `/Subtype /Image` objects in PDF" (mandatory Type 4)** constraint. In practice, `Region2` vector clipping paired with `assetPixels` (`pixelInterpolate = True`) preserves the outer and hole boundaries as vectors. The interior remains a raster image, and gradient quality depends on image resolution and viewer interpolation.

## 3. Daemon Protocol v14 (`RpcRequest`)

- **Session & Scope**: `RequireProtocol` (`version: 14`), `BeginScope`, `EndScope` (`transfer`), `EndSession`
- **3D Mesh Construction**: `RegisterPrimitive` (`Cylinder` / `Sphere` / `Cone`), `RegisterParamSurface`, `RegisterPolyhedron`, `RegisterRevolve`, `RegisterLoft`, `RegisterRegion`, `RegisterExtrude`, `Sweep`, `ImportMesh3D`, `BuildInstancedMesh`, `MeshFromField3D`, `MeshFromImplicit`
- **2D Regularized Regions**: `RegionFromPath`, `RegionFromAsset`, `RegionFromField`, `RegionBool`, `RegionComponents`, `RegionSign`, `RegionSignedDistance`
- **3D Mesh Ops & Queries**: `TransformMesh`, `UpdateMeshVertices`, `MeshSignedDistance3D` (`query.kind = Points` for `meshSignedDistance3D`, `Grid` for `meshSignedField3D`), `SetVertexColors`, `Split`, `BoolOp`, `ProjectMesh`, `IntersectSurfaces`, `IntersectCurveSurface`, `BoundingBox`, `ProjectPoint`, `MeasureScene`
- **2D Assets**: `ImportAsset`, `ImportPdfDoc`, `ExtractPdfPage`, `FormulaAsset`, `ShapeText`, `BuildPositionedGlyphRun`, `GetGlyphRunItems`, `BuildGlyphRunAsset`, `GetGlyphOutline`, `GetRunOutlines`, `BuildPath2D`, `ParseSvgPath`, `BuildPixelAsset`
- **UV Mapping & Rendering**: `WrapWith`, `UnwrapItems`, `Render2DOverlay`, `RenderWith`, `TransformBox`, `StackBoxes`
- **Prepared scenes**: `PrepareScene`, `MeasurePreparedFrame`, `RenderPreparedFrame`
- **Export & Animation**: `ExportPdf`, `ExportSvg`, `ExportGlb`, `BeginAnim`, `PushAnimFrame`, `FinishAnim`, `AbortAnim`

`ExportPdf` takes `path`, `diagram` and `pdf_spec`. Set `text_mode` and nullable `tex_labels` inside `pdf_spec`. Success has `status: PdfReport` and carries the result in `report`. See [protocol.rs](../../../crates/mathdraw-daemon/src/protocol.rs) for the wire fields.

## 4. Core Data Types & Record Fields Appendix

The declarations below show the public constructors and fields of `MathDraw.Core`. Import `TuningSpec` from `MathDraw.Core.Tuning`, `Word8` from `Data.Word` and `ByteString` from `Data.ByteString`. `GlyphRun` is opaque.

### 4.1 Geometry & Spec Records

```haskell
data CylinderSpec = CylinderSpec
  { cylCenter :: Pt3, cylRadius :: Double, cylZMin :: Double, cylZMax :: Double
  , cylUSegs :: Int, cylVSegs :: Int, cylCapped :: Bool }

data SphereSpec = SphereSpec
  { sphCenter :: Pt3, sphRadius :: Double, sphUSegs :: Int, sphVSegs :: Int }

data ConeSpec = ConeSpec
  { coneCenter :: Pt3, coneBottomRadius :: Double, coneTopRadius :: Double
  , coneHeight :: Double, coneUSegs :: Int, coneVSegs :: Int
  , coneCapped :: Bool, coneApexEpsRatio :: Double }

data ParamGridSpec = ParamGridSpec
  { paramUCount :: Int, paramVCount :: Int
  , paramURange :: (Double, Double), paramVRange :: (Double, Double)
  , paramPoints :: [Pt3], paramNormals :: [Vec3]
  , paramUPeriodic :: Bool, paramVPeriodic :: Bool }

data LoftSpec       = LoftSpec { loftUSegs :: Int, loftVSubdivs :: Int, loftClosedU :: Bool, loftSmoothV :: Bool }
data ExtrudeSpec    = ExtrudeSpec { extrudeHeight :: Double, extrudeVSegs :: Int, extrudeCapped :: Bool }
data ProfileRegion  = ProfileRegion { profileOuter :: [Pt2], profileHoles :: [[Pt2]] }
data FillRule       = FillNonZero | FillEvenOdd
data RegionOp       = RegionUnion | RegionIntersect | RegionDifference | RegionXor
data PointClass     = PtOutside | PtBoundary | PtInside
data Field2Spec     = Field2Spec { fieldCols :: Int, fieldRows :: Int, fieldMin :: Pt2, fieldMax :: Pt2 }
data Field3Spec     = Field3Spec
  { field3Nx  :: Int
  , field3Ny  :: Int
  , field3Nz  :: Int
  , field3Min :: Pt3
  , field3Max :: Pt3
  }
data FieldBoundaryMode = FieldOpen | FieldCapBox
data SdfSignMode       = SdfWindingNumber | SdfPseudonormal
data Profile2D      = ClosedProfile [Pt2] | OpenProfile [Pt2]
data SweepSpec      = SweepSpec { sweepCap :: Bool, sweepClosed :: Maybe Bool, sweepClosureEps :: Double }
data RevolveSpec    = RevolveSpec { revolveClampFull :: Bool, revolveClosedV :: Bool, revolveCapEnds :: Bool }
data GeometrySolver = SolverAuto | SolverLightCut | SolverManifold
data BoolOp         = BoolUnion | BoolIntersect | BoolDifference
data BoolSpec       = BoolSpec { boolSolver :: GeometrySolver, boolCreaseAngleDeg :: Double }
data PlaneCutSpec    = PlaneCutSpec { planeCutCap :: Bool, planeCutEps :: Double }
data ImplicitCutSpec = ImplicitCutSpec { implicitCutEdgeLength :: Maybe Double, implicitCutLevel :: Double, implicitCutTolerance :: Maybe Double }
data Cutter             = PlaneCutter Plane3D PlaneCutSpec | MeshCutter Mesh3D | ImplicitCutter ImplicitEq ImplicitCutSpec
data SplitSpec          = SplitSpec { splitSolver :: GeometrySolver, splitCreaseAngleDeg :: Double }
data SplitResult        = SplitResult { splitNegative :: Mesh3D, splitPositive :: Mesh3D }
data MeshImportSpec = MeshImportSpec { importCreaseAngleDeg :: Double, importRecomputeNormals :: Bool, importNormalizeUnit :: Bool }
newtype ImplicitEq  = ImplicitEq String
data SsiSpec        = SsiSpec
  { ssiBbox :: (Pt3, Pt3), ssiGridRes :: Int, ssiTimeoutMs :: Maybe Int
  , ssiMaxNewtonIters :: Int, ssiTol :: Double, ssiMaxTraceSteps :: Int
  , ssiRequireSymbolic :: Bool }
data SsiBackend = SsiSymbolic String | SsiNumericalFallback String
data SsiCompleteness = SsiExact | SsiCandidatesOnly
data SsiResult = SsiResult
  { ssiBranches :: [Curve3D], ssiSingularities :: [Pt3]
  , ssiBackend :: SsiBackend, ssiCompleteness :: Maybe SsiCompleteness }
data SceneMeasure   = SceneMeasure
  { smInkMin :: Pt2, smInkMax :: Pt2
  , smDepthRange :: (Double, Double), smBehindCamera :: Bool }
```
#### Field Contracts & Valid Ranges (4.1)

- **`CylinderSpec` / `SphereSpec` / `ConeSpec`**: World coordinates (`+Z` axis for cylinder/cone). Radii must be positive and finite (`cylZMax > cylZMin`, `coneHeight > 0`; `coneBottomRadius` and `coneTopRadius` non-negative with at least one positive; `coneApexEpsRatio` clamps a near-zero tip radius to avoid degenerate apex triangles). Segment counts: `cylUSegs >= 3`, `cylVSegs >= 1`, `sphUSegs >= 3`, `sphVSegs >= 2`, `coneUSegs >= 3`, `coneVSegs >= 1`.
- **`ParamGridSpec`**: `paramUCount >= 2`, `paramVCount >= 2`, `paramPoints` and `paramNormals` must each have length `paramUCount * paramVCount` (row-major in `u` then `v`, finite values). `paramUPeriodic` / `paramVPeriodic` weld seam edges and wrap chart derivatives.
- **`LoftSpec` / `ExtrudeSpec` / `RevolveSpec`**: `loftUSegs >= 3`, `loftVSubdivs >= 1`; `extrudeHeight > 0`, `extrudeVSegs >= 1`; `meshRevolve` requires `uSegs >= 3`, finite angle span `(a0, a1)` with `a0 /= a1` (radians), and `>= 2` `(r, z)` profile points (`r >= 0`).
- **`Profile2D` / `SweepSpec`**: `ClosedProfile` (`>= 3` points) or `OpenProfile` (`>= 2` points) in the local 2D Frenet/RMF cross-section frame; `sweepClosed = Nothing` auto-detects spine closure within `sweepClosureEps` (world units).
- **`BoolSpec` / `SplitSpec` / `ImplicitCutSpec` / `MeshImportSpec`**: Crease angles (`boolCreaseAngleDeg`, `splitCreaseAngleDeg`, `importCreaseAngleDeg`) are in degrees `[0, 180]`. `ImplicitCutSpec`: `implicitCutEdgeLength` (optional target edge length in world units), `implicitCutLevel` (isosurface threshold `f = level`), `implicitCutTolerance` (optional refinement tolerance). `MeshImportSpec`: supports `.obj` and `.stl`; `importNormalizeUnit = True` rescales to unit bounding radius.
- **`SsiSpec`**: `ssiBbox = (minPt, maxPt)` with finite ordered bounds, `ssiGridRes` in `1..128`, `ssiTimeoutMs` optional positive milliseconds, `ssiMaxNewtonIters >= 1`, `ssiTol > 0`, `ssiMaxTraceSteps >= 1`.


### 4.2 Appearance, Camera, Render & Tuning Records

```haskell
data LineJoin = JoinMiter | JoinRound | JoinBevel
data LineCap = CapButt | CapRound | CapSquare
data StrokeStyle = StrokeStyle
  { strokeColor :: Color, strokeWidth :: Double, strokeDash :: [Double]
  , strokeLineJoin :: LineJoin, strokeLineCap :: LineCap, strokeMiterLimit :: Double
  }
data TransparencyMode = PerFacet | PerSheetGroup | WholeObjectGroup
data ShadingMode      = Faceted | Gouraud
data MeshEdge         = TriangleEdges StrokeStyle | ParameterGrid StrokeStyle
data HiddenStroke     = InScene StrokeStyle | AboveFills StrokeStyle
data SilhouetteSpec   = SilhouetteSpec { visibleOutline :: Maybe StrokeStyle, hiddenOutline :: Maybe HiddenStroke }
data LineVisibility   = HiddenLine | OpaqueOnly
data FogSpec          = LinearFog Color Double Double | ExponentialFog Color Double Double

data MaterialSpec = MaterialSpec
  { matBaseColor :: Color, matBackColor :: Maybe Color
  , matSpecular :: Double, matShininess :: Double, matCreaseAngleDeg :: Double
  , matCelBands :: Maybe Int, matMeshEdge :: Maybe MeshEdge
  , matTransparency :: TransparencyMode, matShading :: ShadingMode }

data LightingSpec = LightingSpec { lightDir :: Vec3, lightAmbient :: Double, lightDiffuse :: Double }
data CameraSpec   = CameraSpec
  { camEye :: Pt3, camTarget :: Pt3, camFovDeg :: Double
  , camOrthoHalfHeight :: Maybe Double, camNear :: Maybe Double, camFar :: Maybe Double }
data RenderSpec   = RenderSpec
  { curveVisibility :: LineVisibility, outlineVisibility :: LineVisibility
  , bgColor :: Maybe Color, renderFog :: Maybe FogSpec }
data ViewSpec     = ViewSpec
  { viewCamera :: CameraSpec, viewLighting :: LightingSpec
  , viewRender :: RenderSpec, viewTuning :: Maybe TuningSpec }

-- Exported by MathDraw.Core.Tuning
data TuningSpec = TuningSpec
  { tunHlrRayBias :: Double, tunHlrRayBiasMin :: Double, tunHlrPierceEps :: Double
  , tunSilOpenRayBias :: Double, tunSilSmoothNormBias :: Double, tunSilSmoothViewBias :: Double
  , tunSilCornerSplitDeg :: Double, tunSilSimplifyPt :: Double
  , tunRasterMaxPx :: Int, tunAntiSeamBevelPt :: Double, tunPanelBorderWidthPt :: Double
  , tunVisibilityBudget :: Word64 }
```

`TuningSpec` [Core/Tuning.hs](../../../haskell/src/MathDraw/Core/Tuning.hs) · `encTuning` [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs)

#### Field Contracts, Defaults & Tuning Reference (4.2)

- **`CameraSpec`**: Right-handed (`look_at_rh`, `+Z` up). `camEye /= camTarget`. `camFovDeg` is the **vertical** field of view in degrees, valid range `(0, 180)`. Setting `camOrthoHalfHeight = Just h` (`h > 0`, world units) switches to orthographic projection. `camNear` and `camFar` default to `0.05` and `500.0` (world units) when `Nothing`, requiring `0 < near < far`.
- **`LightingSpec`**: `lightDir` is a non-zero world-space directional vector toward the light; `lightAmbient` and `lightDiffuse` are non-negative shading weights.
- **`FogSpec`**: `LinearFog color start end` requires finite `0 <= start < end` (camera-space depth); `ExponentialFog color density start` requires finite `density > 0` and `start >= 0`. Invalid parameters fail with `INVALID_FOG`.
- **`MaterialSpec` & `TransparencyMode`**: `matBaseColor` sets front-face sRGB RGBA (alpha controls surface opacity); `matBackColor` optionally overrides back-face color. `matSpecular >= 0`, `matShininess > 0`, `matCreaseAngleDeg` in `[0, 180]`, `matCelBands = Just n` (`n >= 2`) quantizes diffuse lighting. `TransparencyMode`: `PerFacet` composites each translucent triangle individually; `PerSheetGroup` groups coplanar/connected sheet triangles before compositing; `WholeObjectGroup` composites the entire mesh once at uniform opacity.
- **`TuningSpec` defaults & clamping**:
  - `tunHlrRayBias = 0.0025`, `tunHlrRayBiasMin = 0.012`, `tunHlrPierceEps = 1e-6`: scene-scaled ray offset and pierce tolerance for HLR.
  - `tunSilOpenRayBias = 0.004`, `tunSilSmoothNormBias = 0.0015`, `tunSilSmoothViewBias = 0.0004`, `tunSilCornerSplitDeg = 41.4`, `tunSilSimplifyPt = 0.35`: silhouette extraction and simplification tolerances (angles in degrees, simplification in `pt`).
  - `tunRasterMaxPx = 420`: maximum dimension in pixels for rasterized helpers; `encTuning` silently clamps values `< 16` up to `16`.
  - `tunAntiSeamBevelPt = 0.18`, `tunPanelBorderWidthPt = 0.5`: anti-seam bevel and panel border stroke widths in `pt`.
  - `tunVisibilityBudget = 536870912` (**bytes**, 512 MiB; wire field `visibility_budget`): per-view visibility workspace limit. `0` grants no workspace. Applies separately to face ordering and coverage computation for PDF, SVG, and `transformBox`. Coverage includes temporary overlap partitions, emitted fragments and their source indices. Exhaustion reports `VISIBILITY_BUDGET_EXCEEDED` (or `PDF_SHADING` for PDF shading). In `MathDraw.Plain`, override via `defaultView { viewTuning = Just (defaultTuning { tunVisibilityBudget = 64 * 1024 * 1024 }) }`.



#### Stroke geometry

[Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) declares `HiddenStroke`. [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs) defines `encHiddenStroke`. Core RPC v14 uses the same MessagePack representation for `hidden_stroke` and `hidden_silhouette_stroke`. Each field contains `nil` or a map with `placement` (`InScene` or `AboveFills`) and `stroke` (the complete `StrokeStyle`).

See `StrokeStyle`, `LineJoin`, `LineCap`, and `AssetFlattenSpec` in [Core/Types.hs](../../../haskell/src/MathDraw/Core/Types.hs) and `encStroke` in [Core/Encode.hs](../../../haskell/src/MathDraw/Core/Encode.hs). Core RPC v14 requires `line_join` (Miter, Round, Bevel), `line_cap` (Butt, Round, Square), and `miter_limit`. CAS uses v2.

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
data AssetImportKind  = AssetAuto | AssetSvg | AssetImage
data FormulaBackend   = FormulaLaTeX | FormulaTypst
data PixelFormat      = RGB8 | RGBA8
data PixelSpec        = PixelSpec { pixelWidth :: Int, pixelHeight :: Int, pixelFormat :: PixelFormat, pixelInterpolate :: Bool }
data AssetFlattenSpec = AssetFlattenSpec { flattenCurveSteps :: Int }
data FontSource = BundledFont | FontFile FilePath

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

type GlyphId = Int
newtype TextMapping = TextMapping String
-- GlyphRun is opaque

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
  { mdvaFpsNum       :: Int
  , mdvaFpsDen       :: Int
  , mdvaCoordMode    :: CoordMode
  , mdvaCoordScale   :: Double
  , mdvaPlaybackMode :: PlaybackMode
  , mdvaExportPolicy :: ExportPolicy
  , mdvaBackground   :: Color
  , mdvaGopSize :: Int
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
data PenClass = NoPen | VisiblePen | InScenePen | AboveFillsPen
data Endpoint = NaturalEnd | ClosedEnd | ClippedEnd | OccludedEnd | ArrowEnd | JoinEnd
data Edit = Keep | Replace [Path2DItem]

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
data Path2DItem       = Path2DItem { pathCmds :: [PathCmd], pathFill :: Maybe Color, pathFillRule :: FillRule, pathStroke :: Maybe StrokeStyle }
data StampedAsset2D   = StampedAsset2D { stampXPt :: Double, stampYPt :: Double, stampWidthPt :: Double, stampHeightPt :: Double, stampAsset :: Asset2D, stampColor :: Maybe Color }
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

data Curve3D     = Curve3D { curvePoints :: [Pt3], curveTangents :: [Vec3] }
data ConeAlign   = ConeAlignChord | ConeAlignBaseTangent
data MarkerKind  = ScreenMarker Asset2D Double Double (Maybe Color)
                 | ArrowMarker Asset2D Double Double Color
                 | ConeMarker3D Double Double Color ConeAlign
data CurveMarker = CurveMarker { markerPos :: Double, markerKind :: MarkerKind }
data Label3D     = Label3D { labelAnchor :: Pt3, labelOffsetPt :: Pt2, labelAsset :: Asset2D, labelWidthPt :: Double, labelHeightPt :: Double, labelColor :: Maybe Color }
data Marker3D    = Marker3D { marker3dPos :: Pt3, marker3dAsset :: Asset2D, marker3dWidthPt :: Double, marker3dHeightPt :: Double, marker3dColor :: Maybe Color, marker3dDepthTest :: Bool }
data TexLabel    = TexLabel Int Pt2 String

data MeshNode  = MeshNode { nodeMesh :: Mesh3D, nodeTransform :: Mat4, nodeMaterial :: MaterialSpec, nodeSilhouette :: SilhouetteSpec }
data CurveNode = CurveNode { curveGeometry :: Curve3D, curveVisible :: StrokeStyle, curveHidden :: Maybe HiddenStroke, curveColors :: Maybe [Color], curveMarkers :: [CurveMarker] }
data Scene3D   = Scene3D { sceneMeshes :: [MeshNode], sceneCurves :: [CurveNode], sceneWrapped :: [Wrapped3D], sceneLabels :: [Label3D], sceneMarkers3d :: [Marker3D], sceneOverlays2d :: [Overlay2DLayer] }
```
#### Field Contracts & Semantics (4.3)

- **`PathCmd.ArcTo rx ry rotDeg largeArc sweep endPt`**: SVG-style elliptical arc in mathematical Y-up coordinates (`rx`, `ry` radii in `pt`, `rotDeg` x-axis rotation in degrees, `largeArc` and `sweep` flags, target `endPt`).
- **`UVRect u0 v0 u1 v1` / `WrapSpec` / `WrapStyle`**: `UVRect` maps an asset or polygon into the surface chart parameter box `[u0, u1] × [v0, v1]`. `wrapLift` offsets the decal along the surface normal (world units) to avoid z-fighting; `wrapSubdivMax` caps chart-space subdivision length. `wrapOpacity` is in `[0, 1]`; `WrapBack` chooses `HideBack`, `ShowBack`, or `FadeBack alpha` (`alpha` in `[0, 1]`) for back-facing decals.
- **`ConeAlign`**: Used by `ConeMarker3D radius length color align`. `ConeAlignChord` aligns the cone axis along the chord between the cone base and tip along the curve; `ConeAlignBaseTangent` aligns the cone axis with the exact 3D curve tangent at the base point.
- **`Label3D` vs `Marker3D` vs `StampedAsset2D`**: `Label3D` anchors the asset's bottom-left `(0, 0)` at `project(labelAnchor) + labelOffsetPt` (always drawn above 3D fills). `Marker3D` centers the asset at `project(marker3dPos)` and participates in 3D depth testing when `marker3dDepthTest = True`. `StampedAsset2D` places an asset at explicit 2D panel coordinates `(stampXPt, stampYPt)` in `pt` with dimensions `(stampWidthPt, stampHeightPt)`.
- **`MdvaSpec`**: `mdvaFpsNum > 0`, `mdvaFpsDen > 0`, `mdvaCoordScale > 0` (quantization ticks per `pt` for `CoordI32PlanarDelta`), `mdvaGopSize >= 1`.
- **`MeshNodeId` lifetime**: Opaque node IDs returned by `preparedMeshNodes` are valid only for the `PreparedScene` from which they were obtained; passing an ID from a different or released `PreparedScene` fails.

