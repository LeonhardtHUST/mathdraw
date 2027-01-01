# MathDraw Lab API Reference

`mathdraw-lab` is built directly on `MathDraw.Core`. Module declarations live in [mathdraw-lab.cabal](mathdraw-lab.cabal) and sources live in [src/MathDraw/Lab](src/MathDraw/Lab). Run `python3 -B lab/scripts/check_lab.py --all` from the repository root to verify public modules, manual coverage, numerical counterexamples, proof statuses, and rendered figures.

## Import Convention

```haskell
import MathDraw.Lab
import qualified MathDraw.Core as C
import qualified MathDraw.Lab.Formula as F
import qualified MathDraw.Lab.Picture as Pic
```

The package exposes 20 public modules. The umbrella module [MathDraw.Lab](src/MathDraw/Lab.hs) re-exports 16 submodules: `Base`, `Layout`, `Style`, `Theme`, `Euclid`, `GeometricScene`, `Annotation`, `Calculus`, `Geometry`, `VectorFields`, `Surfaces`, `Topology`, `Animation`, `DiffusionCurves`, `Manifold`, and `Sketch`. Import `MathDraw.Lab.Formula`, `MathDraw.Lab.Runner`, and `MathDraw.Lab.Picture` explicitly for formula sessions, batch export, and declarative pictures. `MathDraw.Lab.Internal.*` is package-internal.

## 1. `MathDraw.Lab.Base` — Core Types, Pipelines & Palette

All 2D and 3D figures share the unified type `type Figure = C.Draw C.Box2D`.

| Category | Exports | Description |
| :--- | :--- | :--- |
| Types & pipelines | `Figure`, `(\|>)`, `((>>>))` | `Figure` is `C.Draw C.Box2D`; `\|>` chains left-to-right pipelines (e.g. `plot f (-3, 3) \|> withGrid \|> render2d`). |
| Resource scope | `panelScope :: Figure -> Figure` | Isolates temporary daemon resource lifetimes per panel. |
| Color & strokes | `rgb`, `rgba`, `strokeOf`, `dashedStroke` | Constructs sRGB colors (`[0, 1]`) and solid/dashed `C.StrokeStyle` values. |
| Built-in palette | `inkBlack`, `slateGray`, `gridGray`, `axisGray`, `steelBlue`, `crimsonRed`, `forestGreen`, `warmAmber`, `paperWhite` | Ready-to-use publication colors. |
| Diagnostics | `callerLocation`, `labError`, `labResult` | `labResult :: (HasCallStack, Show e) => Either e a -> C.Draw a` lifts pure errors with call-site info into `C.Draw`. |

## 2. `MathDraw.Lab.Layout` — Multi-Panel Composition

Supports horizontal, vertical, and grid composition on pure `C.Box2D` values or monadic `Figure` values (`M` suffix).

| Export | Signature | Description |
| :--- | :--- | :--- |
| `hstack` / `vstack` | `[C.Box2D] -> C.Box2D` | Tight horizontal / vertical concatenation. |
| `hstackSep` / `vstackSep` | `Double -> [C.Box2D] -> C.Box2D` | Horizontal / vertical concatenation with spacing in `pt`. |
| `hstackM` / `vstackM` | `[Figure] -> Figure` | Monadic `Figure` horizontal / vertical concatenation. |
| `hstackSepM` / `vstackSepM` | `Double -> [Figure] -> Figure` | Monadic `Figure` concatenation with spacing in `pt`. |
| `gridM` / `gridSepM` | `Int -> [Figure] -> Figure` / `Int -> Double -> Double -> [Figure] -> Figure` | Multi-row grid with column count (`gridSepM cols colGap rowGap`). |

## 3. `MathDraw.Lab.Style` — Local Style Overrides

Uses `Setting a` (`Inherit | Set a`) `Semigroup` semantics so style fields override cleanly with `<>`.

| Exports | Description |
| :--- | :--- |
| `StyleSpec`, `emptyStyle`, `defaultTheme2D` | 2D style record and defaults. |
| `fill`, `noFill`, `stroke`, `noStroke` | Fill and stroke color controls. |
| `strokeWidth`, `opacity`, `dashed`, `solidLine` | Stroke width (`pt`), opacity, and dash settings. |
| `validateStyle`, `resolveStyle`, `resolveMaterial3D` | Validates color ranges and resolves `StyleSpec` into `ResolvedStyle` or a 3D material. |

## 4. `MathDraw.Lab.Theme` — Two-Layer Publication Themes

`AxisLayout`, `ArrowPlacement`, `TickPlacement`, `GridStyle`, `TickBackground`, and `LegendMode` describe axis layout, arrowheads, ticks, grids, tick backgrounds, and legends.

Decouples **global figure grammar** (`FigureTheme`) from **composable 2D coordinate chrome** (`PlotChrome`), both overriding via `<>`.

### Global Figure Grammar (`FigureTheme`)
- **Stroke ladder**: `StrokeScale` and presets `tikzStrokeScale`, `monographStrokeScale`, `scientificStrokeScale`.
- **Palette & typography**: `FigurePalette`, `TypographyMode` (`TypoTeXMath` / `TypoSans`), `ArrowTip`, `figureAccent :: FigureTheme -> Int -> C.Color`, `figureMonographDash :: Int -> [Double]`.

### Composable Coordinate Chrome (`PlotChrome`)
Start from `emptyChrome` and compose with `<>`:
- **Axes**: `axesOrigin` (origin cross), `axesBoxed` (four-sided frame), `axesHalfOpen` (bottom/left open axes).
- **Arrows & ticks**: `arrowsNone` / `arrowsPositive` / `arrowsBoth`, `ticksStraddle` / `ticksOutside`, `axisOvershoot`, `tickHalfLength`.
- **Grid, tick background & legend**: `gridOff` / `gridMajor`, `tickBgTransparent` / `tickBgHalo`, `legendOff` / `legendBox`.
- **Resolution**: `resolvePlotChrome :: PlotChrome -> PlotChrome -> ResolvedPlotChrome`.

### Built-In Publication Presets (`PlotTheme`)
- `themeTextbook`: textbook style (origin axes, stealth arrows, transparent tick backgrounds, TeX math labels).
- `themeMonograph`: monochrome print monograph style (black ink + automatic dash hierarchy).
- `themeScientific`: scientific journal style (boxed frame, sans-serif, major grid, legend box).

## 5. `MathDraw.Lab.Calculus` — 2D Calculus & Function Plotting

`CurveSpec` describes a single curve. Automatic y-ranges are estimated from finite samples, leaving clearance around declared discontinuities. Because discrete sampling alone cannot decide continuity, declare known singularities via `withDiscontinuities`. `render2d` fails when no valid curves or ranges exist.

The default is a drawing grid, not an anti-aliasing guarantee. Use
`withSampleIntervals n plotSpec :: Either String Plot2D` to select 16–65,536
base intervals (default 240). The unbroken domain gets that count; across
declared breaks the count is apportioned by width, with at least 8 per piece.
All layouts, fills and automatic y bounds use the selection. For a known
smallest period, choose several samples per period and compare a finer,
differently spaced grid. For a separate midpoint check on one continuous
domain, `probeCurveSampling n absTol f (a,b)` compares the function to the
endpoint chord once per interval, using at most `2*n+1` evaluations. The
tolerance is in y units. It returns a list of `SamplingIssue`: nonfinite
values, unresolved intervals, or deviations exceeding the tolerance. No issues
means only that the probes agreed. For example, on [0,1] with n=240,
`cos(480*pi*x)` disagrees at the midpoints, but `cos(960*pi*x)` can agree at
all tested points despite oscillating. Split known discontinuities yourself.

Standard pipeline: `plot f (a, b) |> addCurveAuto ... |> withPlotTheme themeTextbook |> render2d`.

| Category | Exports | Description |
| :--- | :--- | :--- |
| Creation & curves | `plot`, `plotWith`, `addCurve`, `addCurveAuto`, `addCurveStyled` | Build a `Plot2D` and add curves; `addCurveAuto` assigns theme colors or monograph dash styles automatically. |
| Shading & points | `addShadedIntegral`, `addPointMarker` | Definite-integral fill regions and discrete point markers. |
| Math labels | `addMathLabel`, `labelAt`, `labelOnCurve` | Place LaTeX formula annotations at coordinates or directly along curves. |
| Themes & viewport | `withPlotTheme`, `withChrome`, `withTheme`, `withViewport` | Attach publication themes, override `PlotChrome`, and set viewport dimensions (`pt`). |
| Axes & layout | `withXRange`, `withYRange`, `withXTicks`, `withYTicks`, `withAxes`, `withGrid`, `withTitle`, `withLabels`, `withLegend` | Configure domain/range, ticks, title, axis labels, and legend. |
| Singularities | `withAsymptotes`, `withDiscontinuities` | Draw vertical asymptotes and break curves cleanly across discontinuities. |
| Rendering | `render2d :: Plot2D -> Figure` | Render the final vector `Figure`. |

## 6. `MathDraw.Lab.Euclid` — 2D Synthetic Geometry, Inversion, Hyperbolic Geometry & Auto-Labels

### Pure Geometric Constructions
- **Vectors & transforms**: `dist2`, `midpoint2`, `lerp2`, `unit2`, `perp2`, `projectOntoLine`, `reflectOverLine`, `parallelThrough`, `squareFromEdge`.
- `interLL a b p q` returns `Either ConstructionError C.Pt2`, distinguishing degenerate, parallel, and coincident lines. `unit2`, `projectOntoLine`, and `reflectOverLine` also reject zero-length directions.
- `interLC a b center radius` returns `Either ConstructionError CircleHit`: `Left NoIntersection`, `Right (Tangent p)`, or `Right (Secant p q)` ordered along the line. `chordEnds` and `euLineInCircle` require two distinct intersections. `interLCNextTo` and `interLCOther` pick the closer/farther hit (the latter rejects tangents).
- `invertPoint` reports `InversionPole` at the inversion center; `invertCircle` reports `LineImage` for circles passing through the center. `poincareGeodesic` accepts two distinct points inside the open unit disk and returns `Either ConstructionError Geodesic` (`Diameter` or `OrthogonalCircle center radius`).
- `Triangle` is a 3-tuple of 2D points. Centers and circles requiring non-degeneracy return `Either ConstructionError a`; `centroid` and `medialTriangle` are purely affine. Discriminants and determinants are evaluated in exact rationals from the input floats; square roots and output points are floating-point approximations, returning `UnrepresentableResult` if two distinct intersections collapse after rounding.

```haskell
chord = interLC (-2,0) (2,0) (0,0) 1 >>= chordEnds
drawing = do
  (a,b) <- labResult chord
  let items :: [EuclidItem]
      items = [euCircle slateGray 0.5 (0,0) 1, euSegment inkBlack 1 a b]
      scene = euclidScene (ptFigure themeTextbook) (-2,2,-2,2)
                (C.Viewport 160 160) items
  renderEuclid scene
```

- **Triangle centers & derived triangles**: `centroid`, `circumcenter`, `orthocenter`, `eulerCenter`, `incenter`, `lemoinePoint`, `excenters`, `spiekerCenter`, `medialTriangle`, `incentralTriangle`, `symmedianTriangle`, `ninePointCircle`, `excircle`.

### Themed Primitives & Automatic Label Placement
- Each `EuclidItem` represents a shape, mark, label, clipped group or compound fill. Pass a list of items to `euclidScene th bounds viewport items` to build a scene of type `EuclidScene`. Within each group, `renderEuclid` draws ordinary items in list order and places automatic labels last.
- **Solid marks**: `EuPolygonMark [Pt2] Color` represents a solid-filled polygon mark in world coordinates that stays solid under sketch hatching (use `euFillPolygon` for ordinary filled regions).
- **Primitives**: `euSegment`, `euDashed`, `euPolygon`, `euFillPolygon`, `euFillEvenOdd`, `euCircle`, `euFillCircle`, `euSemicircle`, `euLineInCircle`, `euPoincarePoly`.
- **Circle clipping**: `euClipCircleIn`, `euClipCircleOut` (exact `OverlayGroup` clipping).
- **Marks & points**: `euPoint`, `euHollowPoint`, `euRightAngle`, `euSegmentMark`.
- **Labels**:
  - Manual direction: `euLabel` (8-direction `LabelPos`), `euCenterLabel`.
  - Automatic placement: `euAutoLabel`, `euAutoLabels` place labels using actual ink bounding boxes; each circle-clip group lays out and clips its own labels independently. Search is bounded, so dense scenes may still overlap.
- `euFillEvenOdd` accepts polygons (`>= 3` points), circles, and semicircles; unsupported items raise `LAB_EVEN_ODD`.

## 7. `MathDraw.Lab.GeometricScene` — Declarative Constraint Solver & Wu Prover

Pure Haskell hybrid symbolic-numerical engine inspired by Wolfram `GeometricScene` (forward-mode dual Levenberg–Marquardt solver + Ritt–Wu characteristic-set automated theorem prover).

| Category | Exports | Description |
| :--- | :--- | :--- |
| Scenes & variables | `emptyScene`, `GeometricScene` (`SceneSpec`), `PtVar`, `CircVar`, `ScalarVar` | Declare point, circle, and scalar free variables. |
| Entities | `addFreePoint` / `addFreePointNamed`, `addFixedPoint` / `addFixedPointNamed`, `addFreeCircle` / `addFreeCircleNamed`, `addFixedCircle`, `addFreeScalar` | Register free/fixed geometric entities; named entities participate in conjecture discovery and proofs. |
| Sampling & names | `addUnconstrainedPoint`, `addUnconstrainedScalar`, `scenePointNames`, `sceneCircleNames` | Declare sampling parameters and look up named points and circles. |
| Construction steps | `GeometricStep`, `addStep`, `sceneSteps` | `addStep name cs` adds the constraints to the scene and records a step with fields `gsName` and `gsConstraints`. `sceneSteps` returns the steps in declaration order. |
| Declarative constraints (`Constraint`) | `CFixPoint`, `CFixCircle`, `CFixCircleCenter`, `CFixScalar`, `CDistEq`, `CEqualDist`, `CRatioEq`, `CMidpoint`, `CCollinear`, `CParallel`, `CPerpendicular`, `CConcyclic`, `CAngleEq`, `CAngleVal`, `CConvex`, `CCongruentTri`, `CSimilarTri`, `COnCircle`, `CTangentLineSigned`, `CTangentExt`, `CTangentInt`, `CInDisk`, `CInTriangle`, `COnSegment`, `CEqualExpr`, `CPositiveRadius`, `CPositiveArea`, `CDistMin` | Tangency, collinearity, concyclicity, angles, congruence, similarity, convexity, containment, and symbolic expression equality. |
| Solving & sampling | `defaultSolveConfig`, `solveScene`, `randomInstance`, `randomInstances`, `solvedPoint`, `solvedCircle`, `solvedScalar` | Multi-start damped LM solver and random instance generation. |
| Symbolic eval & testing | `GeoExpr` (`ExprDist`, `ExprAngle`, `ExprArea`, `ExprRadius`, arithmetic), `geometricSolveValue`, `geometricSolveValues`, `geometricTest`, `TestOutcome` | Evaluate geometric expressions and test assertions across solved instances. |
| Conjectures & Wu prover | `findGeometricConjectures`, `formatConjecture`, `provePredicate`, `proveConjecture`, `findAndProveConjectures`, `ProofResult`, `ProofStatus`, `ProvedConjecture`, `isProved` | Numerical samples filter candidate `Conjecture`s (`ConjectureKind`); the prover checks algebraic implication independently. |
| Built-in theorem scenes | `sceneMalfatti`, `sceneVarignon`, `sceneEulerLine`, `sceneSimsonLine` | Ready-to-run classical theorem scenes. |

### Numerical Solving, Conjectures and Proofs

`Constraint` uniformly expresses construction relations, local premises in `assuming`, numerical assertions in `geometricTest`, and goals in `provePredicate`. `addConstraint`, `addConstraints`, and `addStep` record constructions; `assuming :: [Constraint] -> SceneSpec -> SceneSpec` conjoins local assumptions in derived scenes. Variable handles record their declaration prefix; duplicate names, out-of-range handles, mismatches, and non-finite inputs are rejected before solving.

| Relation | Mathematical Semantics |
| --- | --- |
| `Distinct a b`, `NonCollinear a b c` | Two distinct points; three noncollinear points (either orientation, implying positive side lengths). |
| `NonZero e`, `Positive e`, `NonNegative e` | $e \ne 0$, $e > 0$, $e \ge 0$ (express $x > y$ as `Positive (ExprSub x y)`). |
| `CPositiveArea a b c m`, `CPositiveRadius c m`, `CDistMin a b m` | Twice signed area, radius, or distance at least $m$ (first two also strictly positive). Unsigned `ExprArea` is half the absolute determinant. |
| `CParallel`, `CPerpendicular`, `CConcyclic` | Zero cross product, zero dot product, or four distinct points with first three noncollinear satisfying the concyclicity determinant (add `Distinct` when non-zero vectors are required). |

`solveScene :: SolveConfig -> SceneSpec -> Either String SolvedScene` computes Jacobians by forward-mode differentiation at smooth inputs, substituting fixed values directly and iterating only over free coordinates (defaults: 160 iterations, 8 restarts, perturbation 0.35, max residual `1e-10`). Results expose `srValues`, `srMaxResidual`, `srIterations`, and `srRestartUsed`. `solvedPoint`, `solvedCircle`, `solvedScalar`, `geometricSolveValue`, and `geometricSolveValues` return `Either String a`. Radii must be non-negative; `CInTriangle` and `CConvex` accept either winding; tangency requires positive radii and distinct circle centers (`CTangentInt outer inner` requires outer radius > inner radius; `CTangentLineSigned` takes direction `+1` or `-1`). `geometricTest :: Double -> [SolvedScene] -> Constraint -> TestOutcome` checks residuals and domains.

`provePredicate :: SceneSpec -> Constraint -> ProofResult` and `proveConjecture` share the exact prover: finite `Double` constants lift to exact binary rationals before squaring and clearing denominators, using `Integer` polynomial arithmetic.

| `prStatus` | Meaning |
| --- | --- |
| `ProofProved` | Every configuration satisfying constructions and explicit premises satisfies the goal. Only this makes `isProved` return `True`. |
| `ProofConditional` | Exact pseudo-remainder vanishes generically, subject to remaining nonzero conditions in `prNonDegeneracy`. |
| `ProofUnproved` | Contradiction, invalid input, unsupported relation, insufficient deduction, or budget exhaustion (does not assert falsehood). |

`prAssumptions` echoes `assuming` inputs; `prNonDegeneracy` lists unresolved elimination conditions; `prCaseSplits` counts checked zero-branches; `prTriangularSize` gives the main triangular-set size. Non-proved `prSummary` values begin with `MathDraw Lab Prover can not prove it now.`. Symbolic deduction supports polynomials, rationals, and direct distance/area comparisons (angles, general nested radicals, and some negative-margin regions are outside scope), bounded by a 2,500-step work budget.

```haskell
stepSummary :: GeometricStep -> (String, Int)
stepSummary step = (gsName step, length (gsConstraints step))

demoProof :: IO ()
demoProof = do
  let (x, s1) = addFreeScalar 0 emptyScene
      (y, s2) = addFreeScalar 1 s1
      u = ExprScalar x
      v = ExprScalar y
      zero = ExprConst 0
      scene = addStep "Zero product" [CEqualExpr (ExprMul u v) zero] s2
      goal = CEqualExpr v zero
      conditional = provePredicate scene goal
      proved = provePredicate (assuming [NonZero u] scene) goal
  print (map stepSummary (sceneSteps scene))
  mapM_ (putStrLn . prSummary) [conditional, proved]
```

From $xy = 0$ alone, $x = 0$ allows arbitrary $y$, so `conditional` reports `ProofConditional`; adding `NonZero u` yields `ProofProved`. Both `sceneEulerLine` and `sceneSimsonLine` assume only `NonCollinear a b c` (including right triangles and vertex coincidences); see [GeometricSceneShowcase.hs](demos/GeometricSceneShowcase.hs).

## 8. `MathDraw.Lab.Annotation` — 2D Labels & Collision Avoidance

Lightweight 2D label placement for `Calculus` and `VectorFields`:
- **Measurement**: `measureFormula :: C.Color -> String -> C.Draw MeasuredLabel`, `measureText :: Double -> C.Color -> String -> C.Draw MeasuredLabel`.
- **Layout & rendering**: `Rect2D`, `LabelSpec`, `PlacedLabel`, `rectsOverlapArea`, `placeLabels`, `renderPlacedLabels`.

## 9. `MathDraw.Lab.VectorFields` — Vector Fields, Streamlines & Contours

`IntegrateSpec` configures integration; `Streamline` and `StopReason` describe trajectories; `ArrowSample` and `ContourSegment` store arrows and contour segments. Saddle cells use the bilinear discriminant, keeping both crossing segments when passing through the saddle.

| Category | Exports | Description |
| :--- | :--- | :--- |
| Numerics | `probeRK4Step`, `defaultIntegrateSpec`, `integrateRK4Dir`, `integrateStreamline`, `sampleVectorGrid`, `marchingSquares`, `finiteDiffGrad`, `colorRamp` | Bidirectional RK4 streamlines, grid sampling, Marching Squares contours, and finite-difference gradients. |
| Plot builder | `fieldPlot2d`, `withFieldArrows`, `withStreamlines`, `withContours`, `withColorbar`, `withFieldTitle`, `withFieldLabels`, `withFieldViewport`, `withFieldPoints` | Pipeline configuration for vector arrows, streamlines, contours, colorbars, and singularity markers. |
| Rendering | `renderField2d :: FieldPlot2D -> Figure` | Render the 2D field `Figure`. |

`integrateStreamline` uses fixed-step classical RK4 for a drawing, not a
validated trajectory. With one forward step of 0.04 from x=1 for x′=−100x
it returns 5 rather than exp(−4). `probeRK4Step h field seed` compares one
step to two half-steps and returns the refined position and their infinity-norm
difference in coordinate units (or an error for unusable/nonfinite data).
This checks **one** step: it is not an adaptive controller, error bound or
stability proof. Compare runs over the same time horizon, use compatible
units or scale the axes, and import a suitable solver's trajectory for
quantitative work.

## 10. `MathDraw.Lab.Geometry` — 3D Modeling, Booleans & Section Rendering

`Shape3D` represents mesh computations, `Item3D` composes scenes, and `SplitSection` describes cuts and sections.

| Category | Exports | Description |
| :--- | :--- | :--- |
| 3D transforms | `Axis`, `Transform3D`, `identity3d`, `translate3d`, `scale3d`, `rotate3d`, `rotateAxis3d`, `mirror3d`, `compose3d`, `transformMatrix`, `transformShape` | Rigid/affine transform constructors and composition. |
| Primitives & sweeps | `curve3d`, `curve3dWithTangents`, `circleProfile`, `sweep`, `sweepWith`, `cylinder`, `cylinderAt`, `sphere`, `sphereAt` | Parametric curves, circular sweeps, and basic analytic solids. |
| Booleans & cuts | `planeZ`, `planeFromNormalPoint`, `planeCutter`, `planeCutterWith`, `defaultSplitSpec`, `defaultBoolSpec`, `differenceWith`, `unionWith`, `intersectWith`, `cutBy`, `lowerHalf`, `upperHalf`, `negativeHalf`, `positiveHalf` | CSG boolean operations and half-space extraction. |
| Scopes & decals | `withShape`, `withShapeIn`, `withSplit`, `withSplitIn`, `wrapFormula`, `wrapFormulaWith` | Share mesh handles across panels and wrap formulas onto surfaces. |
| Scene & rendering | `solid`, `solidAt`, `line3d`, `line3dHidden`, `arrow3d`, `decal3d`, `label3d`, `titleOverlay2d`, `scene3d`, `matteMaterial`, `glossyMaterial`, `silhouetteOutline`, `cameraFrom`, `defaultLighting`, `defaultRender`, `defaultView`, `render3d` | Assemble 3D scenes and 2D overlays into a `Figure`. |
| Core interop | `shapeFromDraw`, `itemFromDraw`, `transformFromMat4` | Seamless bridge to `MathDraw.Core`. |

## 11. `MathDraw.Lab.Surfaces` — Parametric Surfaces & 3D Scalar Fields

- **Display surfaces**: `paramSurfaceDual`, `surfacePointNormal`, `tangentPlanePatch`. The first two use compatibility Dual arithmetic: guarded endpoints and rendering fallbacks do not establish regularity.
- **Checked derivatives and unit normals**: `checkedDerivative sqrt 4 == Right (2,0.25)`; `surfacePointNormalChecked (\u v -> (u,v,sqrt u)) 0 0` rejects the endpoint rather than inventing a normal. Supply a closure over the abstract `CheckedDual` (numeric literals and `checkedConstant` for Double constants). A formula polymorphic in `Floating a` works in either mode. An already evaluated Core Dual cannot recover lost domain information.
- `DifferentialError` distinguishes unsupported real differentiation at an active argument, nonfinite arithmetic, locally nonzero results rounded completely to zero (`UnrepresentableDifferential`), and a bad Jacobian (`FrameError`). Open-domain checks reject active endpoints even for a zero incoming slope: `sqrt (u*u)` at zero is not certified. Constant valid endpoints remain usable. Value-only comparisons are not offered for the checked type; it does not certify user-defined branches, one-sided limits, or all differentiable reformulations.
- Checked local algebra rounds once from rational combinations of the incoming binary64 values; the inverse-trigonometric, hyperbolic and power derivatives also avoid premature range loss in intermediate factors. This is intentionally opt-in. For example, `checkedDerivative (\x -> asinh (1e200*x)) 1` returns a slope near 1, while `checkedDerivative atan 1e200` reports an unrepresentable slope instead of returning zero. These local checks neither recover upstream rounding nor provide certified error bounds for transcendental functions or an entire expression.
- For a regular parametrization, the normal is oriented as ∂u×∂v. Each tangent is independently scaled before the cross product. Zero vectors or parallel partials give no frame; finite directions with sine of the angle at or below 64 binary64 epsilons are rejected as unresolved unless exact rank loss is detected. This is a local floating-point check, not a conditioning guarantee for distant samples.
- `implicitCutter` builds an implicit cutter; `smin` computes polynomial smooth-minimum.
- `Field3D` pairs `C.Field3Spec` with X-fastest, Y-next, Z-slowest little-endian `f64` samples (`field3FromBytes`, `sampleField3D` return `Either String Field3D`; `>= 2` samples/axis, finite positive spans, max 128 MiB, finite values; `blendField3D` requires matching grid specs; pass `field3Spec` and `field3Bytes` to Core).
- `fitOrthoCamera margin viewport camera scenes` shifts eye/target in the camera plane and adjusts ortho half-height from projected ink bounds (`margin` in `pt`; retreats if geometry is behind the camera; fails with `LAB_CAMERA` if margin cannot be satisfied).

```haskell
sphereField spec = do
  field <- labResult (sampleField3D spec (\(x,y,z) -> x*x + y*y + z*z - 1))
  C.meshFromField3D (field3Spec field) 0 C.FieldOpen (field3Bytes field)
```

## 12. `MathDraw.Lab.Topology` — Tori, Knots & Polyhedron Nets

- **Tori & torus knots**: `torusSurface`, `torusKnotPoint`, `torusKnotCurve`, `closedSweep`.
- **Polyhedron unfolding**: `Hinge`, `PolyNet`, `dodecahedronNet`, `unfoldTransforms`, `verifyNetEdges`, `polyNetItems`.

## 13. `MathDraw.Lab.Animation` — Timelines, 3D Rigs & Offline Export

- **Time & easing**: `Easing`, `Timeline`, `defaultTimeline`, `applyEasing`, `frameProgress`, `frameTime`.
- **Motion**: `Motion`, `stillMotion`, `translateMotion`, `spinMotion`.
- **Prepared 3D rigs**: `NamedSolid`, `PreparedRig`, `FrameUpdate`, `prepareRig`, `resolveUpdates`, `renderRigFrame`, `measureRigFrame`, `renderTriptych`, `shipoutRigMdva`.

## 14. `MathDraw.Lab.DiffusionCurves` — Diffusion Canvases, Ribbons & Flow Veils

| Area | Exports & Units |
| --- | --- |
| Paths & stops | `sampleCubicBezier`, `sampleBezierSpline` generate polylines. `DiffusionCurve` interpolates two-sided `ColorStop` and `BlurStop` by cumulative arc length (strictly increasing parameters in `[0, 1]`, RGB in `[0, 1]`, non-negative blur std-dev in domain units). `evalColorStops`, `evalBlurStops` evaluate color and blur. |
| Canvas | `defaultDiffusionCanvasSpec :: DiffusionCanvasSpec` (default 136×96, 240 iterations); `buildDiffusionCanvasScene`, `renderDiffusionCanvas`. |
| Ribbon | `DiffusionRibbonSpec` (top/bottom curves, colors, height function); `buildDiffusionRibbonScene` (80 harmonic iterations), `renderDiffusionRibbon`. |
| Flow veil | `VortexSpec` (Gaussian vorticity); `defaultFlowVeilSpec :: FlowVeilSpec` (128×96, 300 stream-function iterations); `buildFlowVeilNodes (x,y,w,h) spec` (`Either String [C.OverlayNode]`, rect in `pt`); `renderFlowVeil`. |

All three solvers share red-black SOR weighted by actual directional grid steps (at least 2 points/axis). `dcsBudgetBytes`, `drsBudgetBytes`, and `fvsBudgetBytes` cap per-grid memory (`defaultGridBudget` = 256 MiB, computed in `Integer` prior to allocation at 512 B/cell for canvas, 256 B/cell for ribbon, 64 B/cell for flow veil plus streamline/curve storage).

```haskell
figure :: Figure
figure = renderDiffusionCanvas (C.Viewport 280 200) defaultDiffusionCanvasSpec
  [DiffusionCurve [(-1,0),(1,0)] [ColorStop 0 (1,0,0)] [ColorStop 0 (0,0,1)] []]
```

## 15. `MathDraw.Lab.Formula` — Formula Typesetting & Sessions

`SimpleRenderer` wraps synchronous `latex` and `typst` rendering; `liftSimple` lifts them into `FormulaRenderer`. `Formula`, `FormulaMetrics`, and `FormulaItem` hold layout and content; `formulaToOverlay`, `formulaToBox`, and `formulaToPaths` convert outputs.

`withTeXSession` manages a `TeXSession` from `TeXConfig`; `realtimeTeX` exchanges one line per request (canceling or I/O errors close the session and return `FormulaError` on subsequent calls). `fromRecording` replays recorded results.

## 16. `MathDraw.Lab.Runner` — Export & CLI Driver (Explicit Import)

- **Environment**: `daemonSocketFromEnv`, `mathdrawBinFromEnv`, `defaultMdvaSpec`.
- **Single-figure export**: `exportFigure`, `exportFigureBoth`, `runFigure`.
- **Serial & parallel animation export**: `wrapMdvaHtml`, `exportAnimMdva`, `exportAnimMdvaPar`, `exportAnimMdvaParWith`, `exportAnimHtml`, `exportAnimHtmlPar`, `exportAnimHtmlParWith`, `runAnimHtml`, `runAnimHtmlPar`, `runAnimHtmlParWith`.

`exportFigure` selects format by case-insensitive extension; `exportFigureBoth` shares one daemon session. CLI `--both` validates staged files and destinations before atomic per-file renames, restoring the first file if the second rename fails. `--watch` tracks local module imports via `ghc -M` and retains the last published output on compile errors.

## 17. `MathDraw.Lab.Manifold` — Manifold & Topology Diagram Primitives

Deterministic, analytically differentiable manifold primitives built on pure PRNGs and `MathDraw.Core.Dual` (bit-identical for a given seed):

| Area | Exports & Description |
| --- | --- |
| Smooth blobs | `LocalDent`, `BlobSpec`, `defaultBlobSpec` (Fourier radial basis + Gaussian dents, positive radius clamp). `evalBlob`, `evalBlobDual`, `blobPoints`, `blobAnchor`, `blobContains`, `blobMaxCurvature`, `smoothBlob`, `blobOverlapItems`, `intersectConvexPolys`. |
| Map arrows | `MapArrowSpec`, `defaultMapArrow`, `mapArrow` (curved arrows with endpoint trim, uniform arc-length dashes, TeX labels, and world-unit `EuPolygonMark` tips via `maHeadSize`). |
| Path homotopy | `HomotopySpec`, `defaultHomotopySpec`, `evalHomotopy`, `homotopyFamily` (fixed or free-endpoint families $H(t, s)$ with witness annotations). |
| Tubular neighborhoods | `TubularSpec`, `TubularCheck`, `checkTubular`, `tubularNeighborhood` (`Dual` normals & $\kappa_{\max}$, checking local $\epsilon < 1/\kappa_{\max}$ and discrete global non-self-intersection) and `tubularDomainStrip`. |
| Fiber bundles | `FiberShape`, `FiberBundleSpec`, `fiberBundleDiagram` (arc-length fiber placement with Catmull-Rom sections and optional local symmetry arrows). |
| 3D tangent spaces | `TangentSpaceSpec`, `evalTangentFrame`, `tangentSpaceScene` (`paramSurfaceDual` smooth surface, translucent $T_x M$, curve $\gamma(t)$, and tangent vector $v$ from the curve anchored at the requested UV point at t=0). |

### Smooth Blob (`smoothBlob`) Construction

`smoothBlob` generates deterministic, $C^\infty$, closed star-shaped regions for manifold sketches, coordinate charts, and topology cover diagrams (implemented in `lab/src/MathDraw/Lab/Internal/ManifoldMath.hs` and exported from `lab/src/MathDraw/Lab/Manifold.hs`). Identical `blobSeed` and parameter values produce bit-identical geometry, anchors, containment tests, and curvature estimates.

1. **Radial basis function (Fourier harmonics + Gaussian dents)**: On polar angle $\theta \in [0, 2\pi)$,

   $$r_{\text{raw}}(\theta) = 1 + \sum_{k=2}^{K} w_k \bigl(a_k \cos(k\theta) + b_k \sin(k\theta)\bigr) - \sum_{i} d_i \exp\!\left(-\frac{1}{2}\left(\frac{\operatorname{wrap}_\pi(\theta - \theta_i)}{\sigma_i}\right)^2\right)$$

   - Harmonics start at $k = 2$ (skipping the $k = 1$ translational mode so the contour stays centered around the ellipse).
   - High-frequency amplitude decay uses $w_k = A / (k / 2)^{\alpha}$, where $A = \text{blobAmplitude}$ (default `0.16`) and $\alpha = \max(0.5,\ \text{blobSmoothness})$ (default `2.0`).
   - Coefficients $(a_k, b_k) \in [-1, 1]$ come from a pure **SplitMix64** PRNG seeded with `blobSeed xor 0x243f6a8885a308d3` (zero global RNG state).
   - Each `LocalDent` applies a wrapped Gaussian perturbation centered at `dentAngle` ($\theta_i$) with depth `dentDepth` ($d_i$, positive inward) and angular width $\sigma_i = \max(10^{-3},\ \text{dentWidth})$. `wrapPi` folds $\theta - \theta_i$ into $[-\pi, \pi)$ to preserve $C^\infty$ continuity across the seam.
   - Final radius is clamped to $r(\theta) = \max(r_{\text{raw}}(\theta),\ r_{\min})$ with $r_{\min} = \max(10^{-3},\ \text{blobMinRadius})$ so deep dents never cross the origin or self-intersect.

2. **Elliptical scaling and rigid transform**: Scaled by `blobAspect = (rx, ry)` (default `(1.6, 1.1)`), rotated by `blobAngle` ($\varphi$), and translated to `blobCenter = (cx, cy)`:

   $$\begin{pmatrix} x(\theta) \\ y(\theta) \end{pmatrix} = \begin{pmatrix} c_x \\ c_y \end{pmatrix} + \begin{pmatrix} \cos\varphi & -\sin\varphi \\ \sin\varphi & \cos\varphi \end{pmatrix} \begin{pmatrix} r_x \, r(\theta) \cos\theta \\ r_y \, r(\theta) \sin\theta \end{pmatrix}$$

3. **Forward-mode `Dual` derivatives and analytic queries**:
   - `evalRadiusDual` and `evalBlobDual` operate on `MathDraw.Core.Dual` (`wrapPiDual` preserves the derivative component), powering exact velocities (`curveVelocityDual`) and sampled curvature (`blobMaxCurvature`).
   - `blobAnchor sp rho th` linearly interpolates between `blobCenter` and boundary point $\gamma(\theta)$ for $\rho \in [0, 1]$.
   - `blobContains` maps a query point back to normalized ellipse coordinates $(u_x, u_y)$, evaluates $\theta = \operatorname{atan2}(u_y, u_x)$, and checks $\sqrt{u_x^2 + u_y^2} \le r(\theta)$ analytically without polygon approximation.

4. **`defaultBlobSpec` defaults**: `blobCenter = (0.0, 0.0)`, `blobAspect = (1.6, 1.1)`, `blobAngle = 0.0`, `blobHarmonics = 5`, `blobAmplitude = 0.16`, `blobSmoothness = 2.0`, `blobDents = []`, `blobMinRadius = 0.25`, `blobSamples = 160` (clamped to $\ge 12$ in `blobPoints`).

## 18. `MathDraw.Lab.Sketch` — Orthogonal Hand-Drawn Style Converter

Given identical seed and geometry, `Sketch` emits reproducible hand-drawn strokes, hatching, and glyphs in paper coordinates (`pt`).

| Area | Exports & Description |
| --- | --- |
| Styles & presets | `SketchFillStyle` (`SketchFillSolid`, `SketchFillHachure`, `SketchFillCrossHatch`, `SketchFillZigZag`), `GlyphSketchMode` (`GlyphWobble`, `GlyphHatch`, `GlyphOutlineOnly`), `SketchStyle`, `defaultSketchStyle`, `sketchExcalidraw`, `sketchPencil`, `sketchGlyph`, `sketchTitleHatch`. |
| Low-level paths | `sketchSegment`, `sketchPolyline`, `sketchPolygon`, `sketchCircle`, `sketchPath`, `sketchPathItem`, and holed even-odd scanline hatching `hachureFillRings`. |
| Layers & Euclid | `sketchOverlay` recursively sketches `Overlay2DLayer` paths/groups; `sketchEuclid` converts `EuclidItem` (including `Manifold` items) while keeping solid marks and labels crisp. |
| Regions | `sketchRegion` hatches all components, holes, and nested islands of a `Region2` from one shared origin and vector clip. |
| Text | `GlyphLayout` (`PerGlyph` / `JoinedRun`), `sketchText` (preserves original `TextMetrics`), `sketchGlyphOutlines`. |
| Formulas | `sketchFormula` applies one shared deformation across formula glyphs, rules, and vector stamps. |
| Projected strokes | `sketchPen` reads source stroke chain, arc length, and endpoints to emit reproducible strokes. |
| Projected hatching | `hatchShadow` reads visible band outer rings and holes (cross-hatch darks, single-hatch midtones, leave highlights clean). |

### Regions and Text

[Sketch](src/MathDraw/Lab/Sketch.hs) returns `[C.OverlayNode]`. Place them in order inside a `C.Overlay2DLayer` to preserve hatch clipping and outlines above fills (`F` refers to [MathDraw.Lab.Formula](src/MathDraw/Lab/Formula.hs)).

```text
sketchRegion :: SketchStyle -> Int -> Maybe C.Color -> Maybe C.StrokeStyle
             -> C.Region2 -> C.Draw [C.OverlayNode]
sketchPathItem :: SketchStyle -> Int -> C.Path2DItem -> [C.OverlayNode]

data GlyphLayout = PerGlyph | JoinedRun
sketchText :: SketchStyle -> GlyphLayout -> C.TextSpec -> C.Pt2 -> C.Color
           -> String -> C.Draw (C.TextMetrics, [C.OverlayNode])
sketchFormula :: SketchStyle -> C.Pt2 -> Double -> F.Formula -> C.Draw [C.OverlayNode]
```

**Regions.** `sketchRegion style tag fill outline region` extracts outer rings and holes from `C.Region2` (`sketchPathItem` handles pure paths directly). `tag` distinguishes strokes under the same seed; `fill` and `outline` may each be `Nothing`. Hatching clips completed strokes (including wobble, caps, and turnbacks) under even-odd winding; `skHachureAngle` is in degrees, and `skHachureGap` / `skHachureWidth` are finite positive `pt`.

**Text.** `sketchText style layout spec origin ink text` shapes once at baseline `origin` and returns original `TextMetrics` (pure whitespace advances without ink):
- `PerGlyph` perturbs each positioned glyph independently (use `sketchGlyphOutlines` for already-positioned glyph outlines).
- `JoinedRun` merges the entire run's ink before deforming along one baseline, ideal for cursive scripts and combining marks (see [Joined-Run Geometry](../docs/dev/ARCHITECTURE.md#joined-run-geometry)).

Zero `skGlyphJitter` and `skRoughness` preserve exact coordinates; `skGlyphMode` selects solid, outline-only, or hatched glyphs.

**Formulas.** `sketchFormula style origin em formula` uses finite positive `em` to scale wobble and pen width while `formula` sets layout size, subdividing long segments so fraction bars and radicals follow the hand-drawn wave:

| Formula Part | Sketched Output |
| --- | --- |
| `FormulaGlyphs` | Uses shaped runs preserving positions and colors. |
| `FormulaPath` | Preserves fill rule and stroke. |
| `FormulaStamp` | Merges vector asset fills into monochrome outlines scaled by stamp size/offset (`stampColor` or dark ink; rasters cannot be vectorized). |

```haskell
shadeRegion :: C.Region2 -> C.Draw [C.OverlayNode]
shadeRegion = sketchRegion (sketchPencil 17) 1 (Just steelBlue) Nothing

joinedLabel :: C.TextSpec -> String -> C.Draw (C.TextMetrics, [C.OverlayNode])
joinedLabel spec = sketchText (sketchTitleHatch 64) JoinedRun spec (10,32) inkBlack

handwrittenIntegral :: C.Draw [C.OverlayNode]
handwrittenIntegral = do
  asset <- F.latex "$\\displaystyle\\int_0^\\infty e^{-x^2}\\,dx=\\frac{\\sqrt{\\pi}}{2}$"
  let (w,h) = C.assetSizePt asset
      stamp = C.StampedAsset2D 0 0 w h asset (Just inkBlack)
      formula = F.Formula (F.InkOnly w h) [F.FormulaStamp stamp]
  sketchFormula (sketchGlyph 29) (10,12) 12 formula
```

### Sketch Acceptance

Run from the repository root:

```sh
python3 -B lab/scripts/check_lab.py --all
python3 -B lab/scripts/mathdraw-lab lab/demos/SketchShowcase.hs --target figure -o review/lab/28_sketch_showcase.pdf --both
```

| Target | [Regressions.hs](test/Regressions.hs) & Review Checks |
| --- | --- |
| Hatching & coverage | 12×12 pt square with `[4,8]×[4,8]` hole (4 pt gap) must not cross the hole; 10×500 pt rect at 1 pt gap reaches `y = 499.5`. |
| Boolean regions | `regionProbe` verifies union, intersect, diff, xor, nested islands, and a 2 pt narrow bridge (5 pt width, 4 pt gap); empty/no-pen produces zero ink. |
| Export pixels | [`check_region_ink`](scripts/check_lab.py) renders PDF and SVG at 8 px/pt via Poppler and `librsvg`, checking interior misses and exterior ink bleed outside a 1 px AA band. |
| Cursive & positioning | `joinedArabic` compares explicit vs. inferred script on `الرياضيات والهندسة` (single, 8× repeated, diacritics, padding); zero wobble matches coordinates exactly; `shapedText` also checks Latin, CJK, Hebrew, and whitespace. |
| Formulas & marks | `formulaInk` verifies glyphs, strokes, and scaled stamps; `mapArrow` solid tips remain solid under nested clips and all four fill styles. |

Compendium page 117 ([SketchShowcase.hs](demos/SketchShowcase.hs)) shows boolean regions, cursive Arabic vs. per-glyph Hebrew, LaTeX vs. sketched Gaussian integral, and manifold arrows. Page 118 Panel B illustrates alternative selections in [Post-Projection Transforms](../docs/dev/ARCHITECTURE.md#post-projection-transforms).

### Projected Brushes

Both brushes in [Sketch.hs](src/MathDraw/Lab/Sketch.hs) pass to `MathDraw.Core.rewrite` with signature `SketchStyle -> C.PaintView -> Either C.DrawError C.Edit`: `sketchPen` targets `StrokeForm`, and `hatchShadow` targets `BandForm` after `makeBands` (splitting shadow tiers at band fractions `0.25` and `0.5`, or actual luminance for constant fields).

```haskell
firstCurve :: C.BoxTransform
firstCurve = C.keepOnly (C.allOf
  [ C.atPanel [1], C.fromNode (C.CurveAt 0), C.visiblePen
  , C.roles [C.CurveRole], C.formIs C.StrokeForm ])

drawRims :: C.Box2D -> C.Draw C.Box2D
drawRims panel =
  let rims = C.allOf [C.roles [C.OutlineRole], C.formIs C.StrokeForm, C.visiblePen]
  in C.transformBox (C.rewrite rims (sketchPen (sketchPencil 11))) panel
```

The kernel preserves clips, parent opacity, dash phase, and paint order. See [BoxTransformShowcase](demos/BoxTransformShowcase.hs) and [Post-Projection Transforms](../docs/dev/ARCHITECTURE.md#post-projection-transforms).

## 19. `MathDraw.Lab.Picture` — Declarative 2D & 3D Picture EDSL (Explicit Import)

TikZ-inspired declarative EDSL providing `picture3d` (`Pic3D ()`), `picture2d` (`Pic2D ()`), and axis-free `canvas2d` (`Canvas2D ()`). Not re-exported from `MathDraw.Lab` to avoid short-name collisions (`fill`, `stroke`, `sphere`, `plot`). User scripts only need `import MathDraw.Lab.Picture` with **zero `LANGUAGE` pragmas** (GHC type-level extensions are confined to library internals).

| Category | Exports | Description |
| :--- | :--- | :--- |
| Entrypoints & export | `Figure`, `Pic3D`, `picture3d`, `Pic2D`, `picture2d`, `Canvas2D`, `canvas2d`, `savePdf`, `saveSvg` | `picture3d :: [SceneOpt] -> Pic3D () -> Figure`; `picture2d :: [PlotOpt] -> Pic2D () -> Figure`; `canvas2d :: [CanvasOpt] -> Canvas2D () -> Figure`; `savePdf` / `saveSvg` export via `MATHDRAW_SOCKET`. |
| Shared & 3D scene options | `SceneCanvasOpt`, `size`, `postProcess`, `SceneOpt`, `LightPreset`, `HiddenStyle`, `view`, `eyeAt`, `camRadius`, `autoFit`, `autoLabels`, `noAutoLabels`, `lighting`, `studio`, `soft`, `dramatic`, `flat`, `background`, `hiddenLine`, `autoHidden`, `dashedHidden`, `noHidden`, `penAndWash`, `engraving`, `sketchOnly`, `compactIso` | `size` and `postProcess` work across all three entrypoints; remaining options configure 3D camera, auto-fit, lighting, hidden-line policy, and `Core.transformBox` style presets. |
| 2D plot options | `PlotOpt`, `textbook`, `monograph`, `scientific`, `xrange`, `yrange`, `xticks`, `yticks`, `showGrid`, `plotTitle`, `axisLabels`, `asymptotes`, `showLegend` | Maps `MathDraw.Lab.Theme` presets, ranges, ticks, grid, title, asymptotes, and legend. |
| 3D primitives & escapes | `SurfaceResult`, `surface`, `surfaceNum`, `plane`, `sphere`, `cylinder`, `draw`, `curve`, `node`, `nodeWith`, `mathNode`, `textNode`, `rawItem`, `rawShape` | `surface` computes exact normals via polymorphic `Dual` AD; `surfaceNum` takes plain `Double` functions; `node` auto-detects `$...$` math vs. plain text; `rawItem` / `rawShape` embed `Item3D` / `Shape3D`. |
| 2D plot primitives & escapes | `plot`, `shade`, `point2d`, `node2d`, `node2dWith`, `rawPlot` | `plot []` follows theme color/dash progression (`monograph` solid/dashed/dotted); `shade` fills integrals; `point2d`, `node2d` / `node2dWith` place markers and inline LaTeX labels; `rawPlot` embeds `Plot2D` combinators. |
| Free 2D canvas options | `CanvasOpt`, `bounds`, `padding`, `canvasBg`, `handDrawn` | Axis-free 2D vector canvas with isotropic auto-framing (preserving circles) and one-line `handDrawn` hatching preset. |
| Free 2D primitives & escapes | `draw2d`, `circle`, `arc`, `polygon`, `dot2d`, `label2d`, `label2dWith`, `rawOverlay` | Polylines/arrows, circles, arcs/sectors, polygons, dots, auto-`$...$` labels, and raw `OverlayNode` escape hatch. |
| Path chaining | `Path3`, `ToPath3`, `(.--)`, `polyline`, `closed` | Chain 3D polylines or closed polygons via `(0,0,0) .-- (1,0,0) .-- (1,1,0)`. |
| Scoped options & type constraints | `Target`, `OptKind`, `Allows`, `Opt`, `color`, `fill`, `stroke`, `thin`, `medium`, `thick`, `veryThick`, `width`, `dashed`, `dotted`, `dashPattern`, `arrow`, `bothArrows`, `matte`, `glossy`, `glass`, `opacity`, `grid`, `noOutline`, `outlineWidth`, `domain`, `domain2`, `samples`, `samples2`, `extent`, `hiddenDashed`, `noHiddenStroke`, `fontSize`, `offset2d`, `legendLabel` | Compile-time option compatibility checking per primitive with readable `TypeError` diagnostics. |
| Palette & colors | `ColorLike`, `rgb`, `rgba`, `red`, `blue`, `teal`, `skyBlue`, `orange`, `amber`, `green`, `navy`, `gray`, `ink`, `white` | Accepted both as standalone options and as arguments to `fill` / `stroke`. |

```haskell
pictureDemo :: Figure
pictureDemo = Pic.picture3d [Pic.view 60 30, Pic.lighting Pic.studio, Pic.engraving] $ do
  Pic.surface [Pic.domain2 (-2, 2) (-2, 2), Pic.fill Pic.teal] (\x y -> 0.4 * x * y)
  Pic.plane   [Pic.glass 0.45, Pic.fill Pic.skyBlue] (0, 0, 0) (0, 0, 1)
  Pic.draw    [Pic.red, Pic.thick, Pic.arrow] $ (0, 0, 0) Pic..-- (1.5, 1.0, 1.2)
  Pic.sphere  [Pic.fill Pic.orange] (0, 0, 0.8) 0.35
  Pic.node    (0, 0, 1.45) "$z = 0.4xy$"

picture2dDemo :: Figure
picture2dDemo = Pic.picture2d [Pic.size 280 205, Pic.monograph, Pic.xrange (-3.5, 3.5), Pic.yrange (-1.15, 1.15)] $ do
  Pic.plot [] (\x -> exp (-0.35 * x * x) * sin (3 * x))
  Pic.plot [] (\x -> exp (-0.35 * x * x))
  Pic.plot [] (\x -> negate (exp (-0.35 * x * x)))
  Pic.node2d (-3.48, 0.90) "$f(x) = e^{-0.35x^2}\\sin 3x$"

canvas2dDemo :: Figure
canvas2dDemo = Pic.canvas2d [Pic.size 240 200, Pic.handDrawn] $ do
  Pic.circle [Pic.dashed, Pic.gray, Pic.thin] (0, 0) 1.0
  Pic.polygon [Pic.fill Pic.skyBlue, Pic.opacity 0.25, Pic.stroke Pic.blue] [(-0.8, -0.5), (0.8, -0.5), (0.0, 0.9)]
  Pic.arc [Pic.fill Pic.orange, Pic.opacity 0.3, Pic.stroke Pic.red] (0, 0) 0.35 0 60
  Pic.draw2d [Pic.red, Pic.thick, Pic.arrow] [(0, 0), (0.7, 0.6)]
  Pic.dot2d [Pic.ink] (0, 0)
  Pic.label2d (0.0, 1.05) "$O$"
```
