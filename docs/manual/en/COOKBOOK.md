# MathDraw Diagramming Cookbook

> 中文版：[`COOKBOOK.md`](../zh-CN/COOKBOOK.md)

Practical patterns for drawing mathematical schematics, textbook figures, and annotated 3D diagrams with `MathDraw.Plain`.

## 1. Schematic & Textbook Diagrams (Orthographic Layout Camera)

Orthographic projection preserves parallel lines and removes scaling with depth. Tilted lengths can still appear shorter. Here `withOrtho 4.2` sets the viewport half-height to 4.2 world units.

```haskell
let cam = defaultCamera
      { camEye    = (8.0, -10.0, 5.5)
      , camTarget = (0.0, 0.0, 0.0)
      } |> withOrtho 4.2
    view = defaultView |> withCamera cam
```

- `CameraSpec` is right-handed (`+Z` up by default, falling back to `+Y` if the view direction is nearly collinear with `Z`).
- To draw a 3D scene illustrating *another* camera (such as a perspective projection diagram), keep the **layout camera** orthographic while computing ray-plane intersections analytically in Haskell using `vAdd`, `vSub`, `vDot`, and `vScale`.
- `projectPoint cam viewport pt3` returns `Draw (Maybe Pt2)`. Handle `Nothing` for a point outside the depth range. A successful projection can lie beyond the sides of the viewport and says nothing about occlusion.

## 2. Labels & Alignment (`Label3D` + LaTeX `graphicx`)

`Label3D` places the bottom-left of the asset at `project(labelAnchor) + labelOffsetPt`, in PostScript points (bp), with +X right and +Y up. For an asset with positive width and height, the helper below centers it at the projected anchor plus `(dx, dy)`.

```haskell
labelCentered :: Pt3 -> Pt2 -> Double -> Color -> Asset2D -> Scene3D
labelCentered anchor (dx, dy) heightPt col asset =
  let (aw, ah) = assetSizePt asset
      w = heightPt * aw / ah
  in labelNode (Label3D anchor (dx - 0.5 * w, dy - 0.5 * heightPt) asset w heightPt (Just col))
```

- `assetFormula FormulaLaTeX` compiles raw LaTeX document body with `amsmath`, `amssymb`, and `graphicx` preloaded (no implicit `$...$`):
  - Math: `assetFormula FormulaLaTeX "$\\varphi$"`
  - Mixed rotated label: `assetFormula FormulaLaTeX "\\rotatebox{32}{$d$ = distance}"`
- `assetFormula FormulaTypst` likewise accepts raw Typst markup (`"$alpha + beta$"`, `"#rotate(32deg)[$d$ = distance]"`).

## 3. Arrows & Double-Ended Dimension Lines

- `CurveMarker.markerPos` is a **normalized arc-length fraction** clamped to `[0.0, 1.0]`.
- `ArrowMarker` expects its 2D `Asset2D` to point along **`+X`** in math Y-up coordinates (e.g., `assetPath` with tip at `(1, 0)` and tail at `(0, ±0.4)`).
- `ConeMarker3D radius len color align` uses world units. The base lies one requested length back along the polyline, bounded by its start. At `markerPos = 0` the direction reverses. Endpoint cones trim the shaft. `ConeAlignChord` pins the tip to the sampled point, so the cone can be shorter on bends. `ConeAlignBaseTangent` follows the tangent at the base and keeps the requested length, so the tip can leave the curve.
- For bidirectional dimension arrows, use `doubleArrowCurve`:

```haskell
dimensionLine :: Pt3 -> Pt3 -> Scene3D
dimensionLine pA pB =
  let arrowMk = ConeMarker3D 0.04 0.14 ink ConeAlignChord
  in doubleArrowCurve (strokeSolid ink 0.7) Nothing arrowMk [pA, pB]
```

### Acute triangles and dimension lines

Close a polygon with `ClosePath`. On open dimension lines, butt caps stop at the specified endpoints along the tangent. The limit of 20 below accommodates a corner of about 6°. The full tip extends half the width times the miter ratio. Lower the limit or choose `JoinBevel` to keep adjacent labels clear. See the [stress demo](../../../examples/plain/stress/StrokeExtremesDemo.hs).

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }
```

## 4. Oblique Planes & Polyhedron Winding

- For an oblique plane use `planeFromPointNormal p n` with `vNorm n > 1e-12`. To draw a finite patch, span a rectangle with two orthonormal vectors perpendicular to `n` and pass its corners to `meshPolyhedron` or sample it with `sampleSurfaceNum`.
- **CCW outward winding**: `meshPolyhedron vertices faces` uses 0-based indices and expects counter-clockwise (CCW) outward winding. If a face looks missing or wrongly shaded, temporarily set `withBackColor (Just (rgb 0.90 0.25 0.25))` on `MaterialSpec` to spot inverted faces immediately.

## 5. Auto-Framing Scenes & Animations (`fitView` / `fitViewFrames`)

Instead of hand-tuning `camEye`, `camTarget`, or `camOrthoHalfHeight` by trial and error, pick your desired viewing direction and projection mode and let `fitView` frame the scene with a target margin in physical units:

```haskell
let vp = Viewport (mm 90) (mm 65)
view <- fitView (pt 12) vp (defaultView |> withCamera myCam) scene
panel <- renderScene view vp scene
```

- For multi-frame animations or rotating figures where every frame must share a single steady camera, pass the frame list to `fitViewFrames (pt 12) vp baseView frames`.

- When the meshes and assets are shared, call `prepareScene` once. Fit the camera with `fitViewPreparedFrames`, then use `renderPreparedFrame` and `shipoutSvg path defaultSvgSpec frame` inside `withScope ReleaseAll` for each frame.

The dodecahedron stress example bundles 70 vector frames into one SVG, plays them at 20 fps, and keeps its first frame visible in static renderers. Generate it with `python3 -B scripts/render_stress.py --figure 10 --format svg`. [Open the SVG](../../../assets/animations/dodecahedron-unfolding.svg) · [Example source](../../../examples/plain/stress/DodecaNetDemo.hs)

When assembling a single SMIL file, preserve each frame’s `viewBox` and path coordinates. Prefix IDs and references with the same frame identifier. See the [assembler](../../../scripts/lib/showcase_svg.py) and [page and animation results](../../dev/SVG.md#frames-and-animations).

## 6. Scalar Field, Centered Glyph Cutout and Extrusion

The field selects an annulus and a central disk. `regionFromAsset` scales the glyph to a height in world units with its lower-left corner at the origin. Translate every ring, including holes, before subtraction. The extrusion uses a separate height along Z.

```haskell
fieldStencil :: Draw ([ProfileRegion], Mesh3D)
fieldStencil = do
  let spec = Field2Spec 160 160 (-2.2, -2.2) (2.2, 2.2)
      field x y =
        let r = sqrt (x*x + y*y)
        in min (abs (r - 1.35) - 0.42) (r - 0.52)
  regField <- regionFromScalarFn spec 0 field
  glyph <- assetText (defaultTextSpec { textSizePt = 32 }) black "M"
  let h = 0.48
      (aw, ah) = assetSizePt glyph
      center (x, y) = (x - h * aw / (2 * ah), y - h / 2)
      rings c = profileOuter c : profileHoles c
  parts <- regionFromAsset h glyph >>= regionComponents
  cutout <- regionFromRings FillNonZero (map (map center) (concatMap rings parts))
  result <- regionBool RegionDifference regField cutout
  comps <- regionComponents result
  solid <- meshExtrude (defaultExtrude { extrudeHeight = 0.65 }) result
  pure (comps, solid)
```

For a masked heatmap, map the returned rings to the same page coordinates as the heatmap before using `clipByRegion` and `paintRegion`. See [Region2Demo.hs](../../../examples/plain/stress/Region2Demo.hs).

### Text and publication

In `MathDraw.Plain`, `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` transfers only the asset to its parent. Reuse a `shapeText` result for measurement, curves or multiple colors. At natural size, add the lower-left ink offset to the baseline when stamping. The default is 10 bp with standard kerning and ligatures. Missing glyphs fail explicitly. Spaces contribute to advance. Place separate lines on explicit baselines as in the [multiline example](../../../haskell/test/TextSpec.hs).

`pdf "plot.pdf" panel` prefers embedding and discards the success report. For auditing, use `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`. See [text runs and PDF policy](PRIMITIVES.md#text-runs-and-pdf-policy).

## 7. Smooth 3D Surfaces, Contour Banding & Legend Spheres

When plotting analytical 3D surfaces (`meshParamSurface` + `meshSplit` along horizontal contour planes), three small tuning details prevent common visual artifacts (see [SurfacePlot3DDemo.hs](../../../examples/plain/haskell/SurfacePlot3DDemo.hs)):

- `defaultMaterial` uses `matCreaseAngleDeg = 32`. To suppress crease lines between samples of a smooth surface, the example sets both `splitCreaseAngleDeg` and `matCreaseAngleDeg` to 180°. `withBackColor (Just col)` sets the base color of the reverse side. Lighting still affects the result.
- Check small bands near extrema for self-occlusion. The example uses `withTuning (Just (defaultTuning { tunSilSmoothNormBias = 0.012, tunSilSmoothViewBias = 0.004 }))`. Adjust these biases to the scene scale and check nearby surfaces for unintended visibility.
- For a sphere of radius $R$ centered on a vertical edge at height $z_c$, orthographic projection at elevation $0 \leq \theta < \pi/2$ gives a lower silhouette crossing at $z_c - R\sec\theta$. The perspective example uses this as an estimate, with the angle to each sphere center and an extra 0.008 world units of clearance.

### Numerical resolution in research figures

On [0,1], 240 uniform intervals sample `cos(480*pi*x)` only at maxima. Lab's
`withSampleIntervals` changes the curve, fill and automatic range sampling
together. `probeCurveSampling` compares independent midpoint values with each
chord; agreement does not rule out sub-grid oscillations. Fixed-step
`integrateStreamline` also has no general accuracy guarantee. Use `probeRK4Step`
for a local full-step/two-half-step comparison and validate against a suitable
solver over the full integration interval before reporting a physical trajectory.
