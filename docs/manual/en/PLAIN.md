# MathDraw Plain Format Reference (`MathDraw.Plain`)

> 中文版：[`PLAIN.md`](../zh-CN/PLAIN.md)

`MathDraw.Plain` is a Haskell2010 module built on `MathDraw.Core`. It provides presets, a pure pipeline operator, vector and matrix operations, analytic sampling and 2D layout.

## 1. Architecture & Module Surface

The module follows the `plain.tex` model. Use a preset as a starting point, then change the record fields that control your figure.

> **Which manual should I read?** Use `MathDraw.Plain` (`PLAIN.md`) for everyday figures. Consult [`PRIMITIVES.md`](PRIMITIVES.md) only when you need raw microkernel primitives or full record field tables, and see [`COOKBOOK.md`](COOKBOOK.md) for schematic/textbook diagramming recipes (orthographic layout cameras, centered labels, oblique planes, and winding checks).

- **Single-import entry**: `import MathDraw.Plain` re-exports `MathDraw.Core`, `MathDraw.Core.Tuning`, and `MathDraw.Core.Dual` together with the helpers listed in this guide.
- **Native Core carriers**: Every `Plain` helper constructs or transforms standard `MathDraw.Core` values (`Mesh3D`, `Curve3D`, `Scene3D`, `ViewSpec`, `Box2D`, `Draw a`). Core primitives and record constructors can be mixed freely without conversion.
- Look for `default*` for presets, `with*` for record updates, `*Node` for scene builders and `sample*` for sampling.

### Design Conventions

- **Scene vs. View separation**: `Scene3D` holds only 3D geometry, decals, labels, markers, and 2D overlays (`Monoid` = list concatenation); `ViewSpec` holds camera, lighting, render visibility/fog, and optional `TuningSpec`. `(|>)` applies pure record transforms without introducing implicit mutable state into `Scene3D`.
- `defaultCylinder` and `defaultSphere` are centered at the origin. `defaultCone` has its base at the origin and extends along `+Z`.
- **Opaque-only silhouette default**: `defaultRender` uses `HiddenLine` for curves and `OpaqueOnly` for mesh silhouettes, matching the standard publication HLR setup.
- **Parameter order**: Pure modifiers (`with*`, `withAlpha`, `mixColor`, `vScale`, `vLerp`, `hcatSep`, `vcatSep`, `padBox`) take configuration parameters first and the target value last so they compose cleanly with `(|>)` and partial application.

### Quickstart: From Zero to Your First Figure

This example draws a segment, a tilted triangle and a sphere centered at the origin, then writes `first.pdf`.

```haskell
module Main (main) where

import MathDraw.Plain

main :: IO ()
main = runMathDrawDefault work >>= either (error . show) pure
  where
    work = do
      tri <- meshPolyhedron [(0, 0, 0), (1.4, 0, 0), (0.5, 1.2, 0.8)] [[0, 1, 2]]
      ball <- meshSphere defaultSphere { sphRadius = 0.35 }
      let scene = seg3d (strokeSolid ink 1.0) Nothing (-1, 0, 0) (1.6, 0, 0)
               <> meshNode tri defaultMaterial (silSolid (strokeSolid ink 0.8))
               <> meshNode ball defaultMaterial noSilhouette
      panel <- renderScene defaultView (Viewport (mm 80) (mm 60)) scene
      pdf "first.pdf" panel
```

### Complete Example: Plane Cut & Pipeline

Add `directory` to the executable’s Cabal dependencies for `createDirectoryIfMissing`.

```haskell
module Main (main) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)

build :: FilePath -> Draw ()
build outPdf = do
  cyl <- meshCylinder defaultCylinder { cylCenter = (1.0, 0.0, 0.0) }
  cut <- meshSplit defaultSplit { splitSolver = SolverLightCut } (PlaneCutter (planeXY 0.65) defaultPlaneCut) cyl

  let mat = defaultMaterial
        |> withBaseColor (rgba 0.70 0.78 0.87 0.56)
        |> withTransparency PerSheetGroup
      sil = silSolid (strokeSolid (rgba 0.14 0.18 0.24 0.90) 0.75)
      scene = meshNode (splitNegative cut) mat sil
           <> meshNodeAt (matTranslate (0.0, 0.0, 0.65)) (splitPositive cut) mat sil
      view = defaultView
        |> withCamera defaultCamera
        |> withTuning (Just defaultTuning { tunPanelBorderWidthPt = 0.0 })

  panel <- renderScene view (Viewport (mm 80) (mm 90)) scene
  pdf outPdf panel

main :: IO ()
main = do
  createDirectoryIfMissing True "review"
  runMathDrawDefault (build "review/demo.pdf") >>= either (error . show) pure
```

## 2. Exported Symbols

### 2.1 Re-exports & Pipeline Operator

```haskell
infixl 8 |>
(|>) :: a -> (a -> b) -> b
```

- `(|>)` is left-associative reverse function application (`x |> f = f x`) with precedence 8, binding tighter than `(<>)` (`infixr 6`) and looser than function application, so record pipelines can be written inline inside `Scene3D` expressions without extra parentheses.

### 2.2 Physical Units & Colors

```haskell
pt   :: Double -> Double
mm   :: Double -> Double
cm   :: Double -> Double
inch :: Double -> Double

rgb       :: Double -> Double -> Double -> Color
rgba      :: Double -> Double -> Double -> Double -> Color
gray      :: Double -> Color
withAlpha :: Double -> Color -> Color
mixColor  :: Double -> Color -> Color -> Color
black     :: Color
white     :: Color
ink       :: Color
```

- Unit helpers convert physical measurements to PostScript points (`1 inch = 72 pt`, `1 mm = 72 / 25.4 pt`, `1 cm = 72 / 2.54 pt`).
- `rgb` and `gray` produce opaque sRGB colors (`alpha = 1.0`); `rgba` is a synonym for `Color`.
- `withAlpha a c` replaces the alpha channel. `mixColor t c1 c2` computes `(1 - t) * c1 + t * c2` per RGBA channel. Use `t` in `[0,1]` for interpolation. Neither helper clamps its arguments.
- `ink` is a dark publication ink tone (`Color 0.11 0.14 0.19 1.0`).

MathDraw dimensions called `pt` use the PostScript point (bp). Use `bp` in TeX for physical 1:1 alignment. One inch is 72 bp or 72.27 TeX pt.

### 2.3 3D Vectors, Planes & 4x4 Transforms

```haskell
-- 3D vector algebra
vAdd    :: Vec3 -> Vec3 -> Vec3
vSub    :: Vec3 -> Vec3 -> Vec3
vScale  :: Double -> Vec3 -> Vec3
vDot    :: Vec3 -> Vec3 -> Double
vCross  :: Vec3 -> Vec3 -> Vec3
vNormSq :: Vec3 -> Double
vNorm   :: Vec3 -> Double
vUnit   :: Vec3 -> Vec3
vLerp   :: Double -> Vec3 -> Vec3 -> Vec3

-- Planes ax + by + cz + d = 0
planeXY              :: Double -> Plane3D
planeXZ              :: Double -> Plane3D
planeYZ              :: Double -> Plane3D
planeFromPointNormal :: Pt3 -> Vec3 -> Plane3D

-- Column-major 4x4 affine matrices
matIdentity   :: Mat4
matTranslate  :: Vec3 -> Mat4
matScale      :: Double -> Mat4
matScaleXYZ   :: Vec3 -> Mat4
matRotateX    :: Double -> Mat4
matRotateY    :: Double -> Mat4
matRotateZ    :: Double -> Mat4
matRotateAxis :: Vec3 -> Double -> Mat4
matMul        :: Mat4 -> Mat4 -> Mat4
matApplyPt    :: Mat4 -> Pt3 -> Pt3
matApplyVec   :: Mat4 -> Vec3 -> Vec3
```

- `vUnit` returns `(0.0, 0.0, 0.0)` when the input norm is `<= 1.0e-12` to avoid `NaN`.
- `planeXY z0`, `planeXZ y0`, and `planeYZ x0` represent `z = z0`, `y = y0`, and `x = x0` with positive axis unit normals; `planeFromPointNormal p n` normalizes `n` via `vUnit`. Supply a normal with length greater than `1.0e-12` to obtain a valid plane.
- Matrix constructors return 16-element column-major matrices. Rotation angles are in radians. `matRotateAxis` uses Rodrigues’ formula; an axis longer than `1.0e-12` is a precondition (a zero/near-zero axis degenerates rather than returning identity—pass `matIdentity` yourself when the axis may vanish). To place a mesh in a scene, use `meshNodeAt` or set `nodeTransform`.
- `matMul a b` computes standard matrix composition `a * b` (applying `b` first, then `a`). `matApplyPt` applies the full affine transform (including translation), while `matApplyVec` applies only the upper-left 3x3 linear part.

### 2.4 Canonical Defaults

```haskell
defaultCamera      :: CameraSpec
defaultLighting    :: LightingSpec
defaultRender      :: RenderSpec
defaultTuning      :: TuningSpec
defaultView        :: ViewSpec
defaultMaterial    :: MaterialSpec
defaultSilhouette  :: SilhouetteSpec
defaultCylinder    :: CylinderSpec
defaultSphere      :: SphereSpec
defaultCone        :: ConeSpec
defaultLoft        :: LoftSpec
defaultExtrude     :: ExtrudeSpec
defaultSweep       :: SweepSpec
defaultRevolve     :: RevolveSpec
defaultSplit       :: SplitSpec
defaultPlaneCut    :: PlaneCutSpec
defaultImplicitCut :: ImplicitCutSpec
defaultBool        :: BoolSpec
defaultMeshImport  :: MeshImportSpec
preserveMeshCoordinates :: MeshImportSpec
defaultFlatten     :: AssetFlattenSpec
defaultTextSpec    :: TextSpec
defaultParagraph   :: Double -> ParagraphSpec
assetText          :: TextSpec -> Color -> String -> Draw Asset2D
stampWrappedLine   :: Color -> Pt2 -> WrappedLine -> Draw (Maybe StampedAsset2D)
overlayWrappedText :: Color -> Pt2 -> WrappedText -> Draw Overlay2DLayer
wrappedTextStamps  :: TextSpec -> ParagraphSpec -> Color -> Pt2 -> String -> Draw (ParagraphMetrics, [StampedAsset2D])
defaultPdfSpec     :: PdfSpec
defaultSvgSpec     :: SvgSpec
pdf                :: FilePath -> Box2D -> Draw ()
defaultWrap        :: WrapSpec
defaultWrapStyle   :: WrapStyle
defaultSsi         :: SsiSpec
```

| Symbol | Type | Default Field Values |
| --- | --- | --- |
| `defaultCamera` | `CameraSpec` | `camEye = (7.4, 5.4, 3.6)`, `camTarget = (0.95, 0.0, 0.32)`, `camFovDeg = 35.0`, `camOrthoHalfHeight = Nothing`, `camNear = Nothing`, `camFar = Nothing` |
| `defaultLighting` | `LightingSpec` | `lightDir = (1.2, 1.0, 2.0)`, `lightAmbient = 0.34`, `lightDiffuse = 0.66` |
| `defaultRender` | `RenderSpec` | `curveVisibility = HiddenLine`, `outlineVisibility = OpaqueOnly`, `bgColor = Nothing`, `renderFog = Nothing` |
| `defaultTuning` | `TuningSpec` | `tunHlrRayBias = 0.0025`, `tunHlrRayBiasMin = 0.012`, `tunHlrPierceEps = 1.0e-4`, `tunSilOpenRayBias = 0.004`, `tunSilSmoothNormBias = 0.0015`, `tunSilSmoothViewBias = 0.0004`, `tunSilCornerSplitDeg = 41.4`, `tunSilSimplifyPt = 0.35`, `tunRasterMaxPx = 420`, `tunAntiSeamBevelPt = 0.18`, `tunPanelBorderWidthPt = 0.5`, `tunVisibilityBudget = 536870912` (bytes per view) |
| `defaultView` | `ViewSpec` | `viewCamera = defaultCamera`, `viewLighting = defaultLighting`, `viewRender = defaultRender`, `viewTuning = Nothing` |
| `defaultMaterial` | `MaterialSpec` | `matBaseColor = Color 0.70 0.78 0.87 0.56`, `matBackColor = Nothing`, `matSpecular = 0.18`, `matShininess = 24.0`, `matCreaseAngleDeg = 32.0`, `matCelBands = Nothing`, `matMeshEdge = Nothing`, `matTransparency = PerSheetGroup`, `matShading = Faceted` |
| `defaultSilhouette` | `SilhouetteSpec` | `visibleOutline = Nothing`, `hiddenOutline = Nothing` |
| `defaultCylinder` | `CylinderSpec` | `cylCenter = (0.0, 0.0, 0.0)`, `cylRadius = 1.0`, `cylZMin = -2.0`, `cylZMax = 2.0`, `cylUSegs = 48`, `cylVSegs = 12`, `cylCapped = True` |
| `defaultSphere` | `SphereSpec` | `sphCenter = (0.0, 0.0, 0.0)`, `sphRadius = 2.0`, `sphUSegs = 48`, `sphVSegs = 24` |
| `defaultCone` | `ConeSpec` | `coneCenter = (0.0, 0.0, 0.0)`, `coneBottomRadius = 1.0`, `coneTopRadius = 0.0`, `coneHeight = 2.0`, `coneUSegs = 48`, `coneVSegs = 12`, `coneCapped = True`, `coneApexEpsRatio = 0.0` |
| `defaultLoft` | `LoftSpec` | `loftUSegs = 32`, `loftVSubdivs = 1`, `loftClosedU = True`, `loftSmoothV = True` |
| `defaultExtrude` | `ExtrudeSpec` | `extrudeHeight = 1.0`, `extrudeVSegs = 1`, `extrudeCapped = True` |
| `defaultSweep` | `SweepSpec` | `sweepCap = True`, `sweepClosed = Nothing`, `sweepClosureEps = 1.0e-4` |
| `defaultRevolve` | `RevolveSpec` | `revolveClampFull = True`, `revolveClosedV = False`, `revolveCapEnds = False` |
| `defaultSplit` | `SplitSpec` | `splitSolver = SolverAuto`, `splitCreaseAngleDeg = 32.0` |
| `defaultPlaneCut` | `PlaneCutSpec` | `planeCutCap = True`, `planeCutEps = 1.0e-8` |
| `defaultImplicitCut` | `ImplicitCutSpec` | `implicitCutEdgeLength = Nothing`, `implicitCutLevel = 0.0`, `implicitCutTolerance = Nothing` |
| `defaultBool` | `BoolSpec` | `boolSolver = SolverAuto`, `boolCreaseAngleDeg = 35.0` |
| `defaultMeshImport` | `MeshImportSpec` | `importCreaseAngleDeg = 35.0`, `importRecomputeNormals = False`, `importNormalizeUnit = True` |
| `preserveMeshCoordinates` | `MeshImportSpec` | Same crease and normals policy; `importNormalizeUnit = False`. |
| `defaultFlatten` | `AssetFlattenSpec` | `flattenCurveSteps = 10` |
| `defaultTextSpec` | `TextSpec` | `TextSpec (FontSpec BundledFont 0 []) (ShapingSpec [] Nothing Nothing Nothing) 10` |
| `defaultParagraph` | `Double -> ParagraphSpec` | `ParagraphSpec maxW AlignLeft 1.0 6.0 WrapOptimalFit True` |
| `defaultPdfSpec` | `PdfSpec` | `PdfSpec PdfPreferEmbedded Nothing` |
| `defaultSvgSpec` | `SvgSpec` | `SvgSpec 0 0` (re-exported from `MathDraw.Core`) |
| `defaultWrap` | `WrapSpec` | `wrapLift = 0.015`, `wrapSubdivMax = 0.04` |
| `defaultWrapStyle` | `WrapStyle` | `wrapOpacity = 1.0`, `wrapTint = Nothing`, `wrapBack = HideBack` |
| `defaultSsi` | `SsiSpec` | `ssiBbox = ((-2.5, -2.5, -2.5), (2.5, 2.5, 2.5))`, `ssiGridRes = 24`, `ssiTimeoutMs = Nothing`, `ssiMaxNewtonIters = 12`, `ssiTol = 1.0e-10`, `ssiMaxTraceSteps = 4000`, `ssiRequireSymbolic = False` |

For an assembly or measured mesh, start with `meshImport preserveMeshCoordinates "board.obj"`.
With the display preset, each ordinary mesh is centered separately and its longest extent is scaled to 2: a 100-unit board and a 10-unit component lose both their 10:1 ratio and their shared origin. The preserving preset keeps source coordinates; it **does not infer units or convert millimetres to metres**. Convert mixed-unit inputs to one explicitly chosen frame and record source units and placements separately. Layout bp (72/inch) are independent of these world coordinates.

- `viewTuning = Nothing` uses the daemon’s defaults. Pass `Just (defaultTuning { ... })` to override selected fields. Ordinary rendering hashes the supplied view, so explicit defaults and `Nothing` can use distinct cache keys.
- The per-view `tunVisibilityBudget` limit applies to each projected face ordering or coverage calculation. PDF, SVG and `transformBox` use this view setting. The daemon cache and output bytes are accounted for separately.

`defaultSsi` leaves `ssiTimeoutMs = Nothing` to use the daemon’s CAS timeout. `ssiRequireSymbolic = False` permits numerical fallback when symbolic solving fails.

### 2.5 Strokes, Silhouettes & Scene Node Builders

`strokeSolid`, `strokeDashed`, and `strokeDotted` use round joins, round caps and a miter limit of 4. Dotted strokes use the width as the dash length. Update the Core record to change these settings.

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }
```

```haskell
strokeSolid  :: Color -> Double -> StrokeStyle
strokeDashed :: Color -> Double -> Double -> Double -> StrokeStyle
strokeDotted :: Color -> Double -> Double -> StrokeStyle

silSolid     :: StrokeStyle -> SilhouetteSpec
silBoth      :: StrokeStyle -> HiddenStroke -> SilhouetteSpec
noSilhouette :: SilhouetteSpec

meshNode            :: Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D
meshNodeAt          :: Mat4 -> Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D
curveNode           :: Curve3D -> StrokeStyle -> Maybe HiddenStroke -> Scene3D
poly3d              :: StrokeStyle -> Maybe HiddenStroke -> [Pt3] -> Scene3D
seg3d               :: StrokeStyle -> Maybe HiddenStroke -> Pt3 -> Pt3 -> Scene3D
doubleArrowCurve    :: StrokeStyle -> Maybe HiddenStroke -> MarkerKind -> [Pt3] -> Scene3D
wrappedNode         :: Wrapped3D -> Scene3D
labelNode           :: Label3D -> Scene3D
marker3dNode        :: Marker3D -> Scene3D
defaultOverlayLayer :: Overlay2DLayer
overlayFromNodes    :: [OverlayNode] -> Overlay2DLayer
overlayFromPaths    :: [Path2DItem] -> Overlay2DLayer
pathItem            :: [PathCmd] -> Maybe Color -> Maybe StrokeStyle -> Path2DItem
overlayFromStamps   :: [StampedAsset2D] -> Overlay2DLayer
overlayNode         :: Overlay2DLayer -> Scene3D
```

- `strokeDotted c w gap` sets the dash pattern to `[w, gap]` (dot length equal to stroke width).
- `meshNode` places a mesh with `matIdentity`; `meshNodeAt xf` sets `nodeTransform = xf` without baking vertices.
- `silBoth vis (AboveFills hid)` draws hidden outlines above the 3D fills. `seg3d vis (Just (InScene hid)) p q` lets the scene attenuate hidden segments. Choose independently for each pen. `curveNode`, `poly3d`, `seg3d` and `doubleArrowCurve` accept `Nothing` to omit hidden segments.
- `HiddenLine` and `OpaqueOnly` decide when to use the hidden pen. Set `outlineVisibility = HiddenLine` to count other translucent surfaces as outline blockers. Width and dash lengths are in bp. Stroke opacity is the alpha of `strokeColor` in `[0,1]`.
- `doubleArrowCurve vis hid mk pts` places outward-pointing markers at both endpoints of `pts`: it uses native dual-end shaft trimming for `ConeMarker3D` and a zero-alpha reversed companion curve for 2D `ArrowMarker` so the stroke is painted once.

**Note. `meshNode` and `meshNodeAt` return `Scene3D`. Use the `MeshNode` constructor for a node record.**

`defaultOverlayLayer` has no clip, `FillNonZero`, opacity 1 and no nodes. `overlayFromNodes`, `overlayFromPaths` and `overlayFromStamps` use the same settings. `pathItem` uses `FillNonZero` for its fill.

`Overlay2DLayer` has no `Monoid` instance. Combine layers as `mconcat (map overlayNode layers)`. The resulting scene preserves list order and each layer’s clip. PDF and SVG paint paths, stamps and nested groups in `overlayNodes` order. See the [symbol index](SYMBOLS.md).

SVG preserves layer order when combining adjacent opaque rectangles of one colour into a single rectangle. Strokes, clips and translucent paints keep their own boundaries. See [SVG output and verification](../../dev/SVG.md).

### 2.6 Record Modifiers

```haskell
-- MaterialSpec modifiers
withBaseColor    :: Color -> MaterialSpec -> MaterialSpec
withBackColor    :: Maybe Color -> MaterialSpec -> MaterialSpec
withShading      :: ShadingMode -> MaterialSpec -> MaterialSpec
withTransparency :: TransparencyMode -> MaterialSpec -> MaterialSpec
withMeshEdge     :: Maybe MeshEdge -> MaterialSpec -> MaterialSpec
withSpecular     :: Double -> MaterialSpec -> MaterialSpec

-- ViewSpec modifiers
withCamera   :: CameraSpec -> ViewSpec -> ViewSpec
withLighting :: LightingSpec -> ViewSpec -> ViewSpec
withRender   :: RenderSpec -> ViewSpec -> ViewSpec
withTuning   :: Maybe TuningSpec -> ViewSpec -> ViewSpec

-- RenderSpec modifiers
withBgColor :: Maybe Color -> RenderSpec -> RenderSpec
withFog     :: Maybe FogSpec -> RenderSpec -> RenderSpec

-- CameraSpec modifiers
withOrtho :: Double -> CameraSpec -> CameraSpec
withClip  :: Double -> Double -> CameraSpec -> CameraSpec
```

- Each modifier updates one or two fields of its target record and is intended for `(|>)` chaining (e.g., `defaultMaterial |> withBaseColor c |> withShading Gouraud`).
- `withOrtho hh` sets `camOrthoHalfHeight = Just hh`; `withClip near far` sets both `camNear = Just near` and `camFar = Just far`.

### 2.7 Analytic & Numeric Sampling

```haskell
sampleSurface    :: (Dual -> Dual -> (Dual, Dual, Dual)) -> (Double, Double) -> (Double, Double) -> (Int, Int) -> (Bool, Bool) -> Draw Mesh3D
sampleSurfaceNum :: (Double -> Double -> Pt3) -> (Double, Double) -> (Double, Double) -> (Int, Int) -> (Bool, Bool) -> Draw Mesh3D
sampleCurve      :: (Dual -> (Dual, Dual, Dual)) -> (Double, Double) -> Int -> Curve3D
sampleCurveNum   :: (Double -> Pt3) -> (Double, Double) -> Int -> Curve3D
```

- All four helpers use `max 1 segs` intervals per axis and include both endpoints. `sampleSurface` evaluates `f` on this grid with U varying fastest. It passes positions and the cross products of the U and V derivatives to `meshParamSurface`. For a periodic axis, make the two boundary samples coincide.
- `sampleSurfaceNum` omits `paramNormals` (`[]`), letting `mathdraw-daemon` estimate smooth vertex normals from the mesh geometry; use it for piecewise or non-differentiable surfaces.
- `sampleCurve` evaluates `f` with `evalWithDeriv` to populate both `curvePoints` and analytical `curveTangents`; `sampleCurveNum` leaves `curveTangents = []`.

### 2.8 Camera Auto-Framing

```haskell
fitView               :: Double -> Viewport -> ViewSpec -> Scene3D -> Draw ViewSpec
fitViewFrames         :: Double -> Viewport -> ViewSpec -> [Scene3D] -> Draw ViewSpec
fitViewPreparedFrames :: Double -> Viewport -> ViewSpec -> PreparedScene -> [[NodeUpdate]] -> Draw ViewSpec
```

- `fitView marginPt viewport view scene` calls `Core.measureScene` up to eight times to center the projected ink and fit the requested margin. It stops early when the scale error is below 0.4% and the center is within 0.5 bp on each axis. At the iteration limit it returns the current view.
- **Framing policy**: preserves the user's viewing direction (`camTarget - camEye`) and projection mode (`camOrthoHalfHeight` for orthographic vs. `camFovDeg` for perspective); automatically pulls `camEye` backward if perspective geometry starts behind the eye (`smBehindCamera == True`), accounts for fixed-`pt` `Label3D` boxes, and sets safe `camNear`/`camFar` clip planes. Empty scenes return `view` unchanged.
- `fitViewFrames marginPt viewport view frames` unions `SceneMeasure` across all frames on each iteration so multi-frame animations share one fixed camera with zero zoom jitter.

- `fitViewPreparedFrames marginPt viewport view prepared updates` measures each frame through the same prepared scene. Pass one list of node updates per frame. The fitted camera can be reused with `renderPreparedFrame`. See the [dodecahedron example](../../../examples/plain/stress/DodecaNetDemo.hs).

### 2.9 2D Box Layout & Default Session Entry

```haskell
hcatSep :: Double -> [Box2D] -> Box2D
vcatSep :: Double -> [Box2D] -> Box2D
grid2D  :: Double -> Double -> [[Box2D]] -> Box2D
padBox  :: Double -> Double -> Box2D -> Box2D

runMathDrawDefault :: Draw a -> IO (Either DrawError a)
```

- `hcatSep` places boxes left to right, vertically centered. `vcatSep` stacks them top to bottom, horizontally centered. The gaps are in bp.
- `grid2D gapX gapY rows` lays out each row independently with `hcatSep gapX` and centers the rows with `vcatSep gapY`. For aligned columns, give corresponding cells equal widths.
- `padBox px py b` surrounds `b` with `strutX px` on left/right and `strutY py` on top/bottom.
- `runMathDrawDefault` connects to the socket path in `MATHDRAW_SOCKET`, falling back to `/tmp/mathdraw-daemon.sock` when unset.

### 2.10 2D Region & Scalar Field Combinators

```haskell
regionFromRings    :: FillRule -> [[Pt2]] -> Draw Region2
regionRect         :: Pt2 -> Pt2 -> Draw Region2
regionDisk         :: Pt2 -> Double -> Int -> Draw Region2
regionHalfPlane    :: Pt2 -> Vec2 -> (Pt2, Pt2) -> Draw Region2
regionFromScalarFn :: Field2Spec -> Double -> (Double -> Double -> Double) -> Draw Region2
regionToPathCmds   :: [ProfileRegion] -> [PathCmd]
paintRegion        :: Maybe Color -> Maybe StrokeStyle -> [ProfileRegion] -> Overlay2DLayer
clipByRegion       :: [ProfileRegion] -> Overlay2DLayer -> Overlay2DLayer
extrudeAsset       :: ExtrudeSpec -> Double -> Asset2D -> Draw Mesh3D
```

- `regionFromRings` closes polygon rings and calls `regionFromPath` with `defaultFlatten` in `Draw`. `regionRect` takes opposite corners. `regionDisk center radius n` uses `max 3 n` sides.
- `regionHalfPlane p n bounds` keeps the part of the rectangle where `(q - p) · n >= 0`. A normal shorter than `1e-12` or a rectangle of zero area gives an empty region.
- `regionFromScalarFn spec level f` samples the rectangle including its boundaries, with X varying fastest. It packs one little-endian `Double` per sample into a single `ByteString` for `regionFromField`.
- `paintRegion` fills or strokes the rings with `FillNonZero`. `clipByRegion comps layer` **replaces** that layer’s clip with an even-odd path. Nest the layer in an `OverlayGroup` to intersect two clips.
- `extrudeAsset spec h asset` uses `h` for the height of the 2D profile in world units and `extrudeHeight spec` for its depth along Z. See the [centered glyph cutout](COOKBOOK.md).

### 2.11 Display-List Transform & Animation Presets

```haskell
rdoWash           :: RdoProfile
rdoGrid           :: RdoProfile
rdoRim            :: RdoProfile
transformLines    :: RdoProfile -> RdoProfile -> BoxTransform
transformCompact  :: BoxTransform
transformBalanced :: BoxTransform
transformContours :: Int -> StrokeStyle -> BoxTransform
animationSvgSpec  :: SvgSpec
animSpecCompact   :: Int -> MdvaSpec
```

- [MathDraw.Plain](../../../haskell/src/MathDraw/Plain.hs) defines `rdoWash`, `rdoGrid` and `rdoRim` as `RdoProfile 0.65 0.5 0.035`, `RdoProfile 0.45 0.5 0.025` and `RdoProfile 0.25 0.25 0.01`. These give maximum error and quantum in pt, then rate weight.
- `transformLines grid rim` simplifies curve and edge strokes with `grid`, and outlines with `rim`. `transformContours levels st` draws luminance contours and simplifies lines. Compose steps left to right with `<>` and execute them with `transformBox program panel`.
- `transformCompact` and `transformBalanced` convert surface meshes to 16 or 24 bands before simplifying strokes. Gamma is 0.86 or 0.90. Minimum component area is 2 or 1 bp² respectively, except on the base band. Nearly constant colors use luminance. Otherwise, if the leading RGB axis explains less than 96% of the variance, both presets report `SCALAR_VARIANCE_TOO_LOW`.
- `shipoutSvg "page.svg" defaultSvgSpec panel` preserves normal precision. `animationSvgSpec = SvgSpec 0.075 2` allows up to 0.075 pt extra mesh displacement and 2 RGB8 levels of change per channel. Pass the export preset explicitly.
- `animSpecCompact fps` takes a positive integer frame rate. It sets `CoordI32PlanarDelta`, `mdvaCoordScale = 16` (a 1/16 bp step), `mdvaGopSize = 60`, predictive paths, looping playback, vector-only export and a white background. The daemon uses 128 ticks per bp only if the RPC omits the scale. The Haskell preset sends 16 explicitly.

## 3. Example Suites

The two directories overlap, and each also contains examples specific to its API.

- `examples/core/{haskell,stress}`: Pure `MathDraw.Core` implementations with zero `MathDraw.Plain` dependency.
- [Plain examples](../../../examples/plain/) use presets and helpers from `MathDraw.Plain` in both `haskell/` and `stress/`.

### Text and publication

In `MathDraw.Plain`, `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` transfers only the asset to its parent. Reuse a `shapeText` result for measurement, curves or multiple colors. At natural size, add the lower-left ink offset to the baseline when stamping. The default is 10 bp with standard kerning and ligatures. Missing glyphs fail explicitly. Spaces contribute to advance. Place separate lines on explicit baselines as in the [multiline example](../../../haskell/test/TextSpec.hs), or use `wrapText` with `defaultParagraph`, `overlayWrappedText`, and `wrappedTextStamps` for automatic paragraph wrapping with baseline-aligned ink compensation.

`pdf "plot.pdf" panel` prefers embedding and discards the success report. For auditing, use `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`. See [text runs and PDF policy](PRIMITIVES.md#text-runs-and-pdf-policy).
