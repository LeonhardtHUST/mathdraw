# MathDraw Quickstart Guide (`QUICKSTART`)

> 中文版本：[`QUICKSTART.md`](../zh-CN/QUICKSTART.md)

If you already have samples, start with the CSV recipe below. If you want to construct a scene, start with the Haskell sphere in section 1.

---

## Plot tabular data without Haskell

Use this route if your instrument, notebook or solver already produced the samples. It draws straight segments from one row to the next: sorting, fitting and interpolation belong to the caller. The example file has a header `x,y`, time in seconds and a dimensionless normalized amplitude.

```sh
cargo build --release --locked -p mathdraw-daemon --bin mathdraw
python3 examples/figure-stream/render.py examples/figure-stream/decay.csv decay.svg \
  --mathdraw ./target/release/mathdraw --x-range 0 3 --x-unit s --y-range 0 1 --y-unit 1
```

Run from the repository root. For an installed binary with figure-stream v1 on your PATH, skip the build and omit `--mathdraw ./target/release/mathdraw`. Change `decay.svg` to `decay.pdf` for PDF. The [sample data](../../../examples/figure-stream/decay.csv) are synthetic: at 1 second the normalized amplitude is about 0.368. The [rendered plot](../../assets/figure-stream-decay.svg) joins the seven samples with six segments. Zooming in does not add samples.

On success the [Python client](../../../examples/figure-stream/render.py) prints a JSON receipt after replacing the output. `inputSha256` identifies the packed floating-point rows, **not** the CSV file; `sha256` identifies the output bytes. Keep the original CSV and experiment notes if you need provenance. The [protocol reference](../../dev/FIGURE_STREAM.md) lists the finite input ranges, row limits and supported mark types. If your CSV exceeds 100,000 rows, add `--profile dense-polyline-v1` to the same command. This explicitly raises the limits from 100,000 rows / 4 MiB to 500,000 rows / 8 MiB of packed input for one polyline. It does not decimate the trace. If the worker cannot fit the whole figure within its limits it fails rather than publishing a shorter one.

For an agent, the [local MCP server](../../../scripts/mathdraw_mcp/README.md) runs on POSIX over stdio. The operator stages the binary rows once in a private directory. The agent calls `mathdraw_capabilities`, submits the figure descriptor and a `dataRef` to `mathdraw_render`, then uses `mathdraw_artifact_verify` to check the saved bytes. The agent passes a name, not a path or a copy of the dataset.

### Plot a field with a hole

The [field CSV](../../../examples/figure-stream/window-field.csv) describes a 6 × 4 mm rectangle with a 2 × 2 mm square cut out of its centre. Eight triangles cover the remaining area. Each row holds the three vertices of **one triangle**, in the order `x0,y0,v0,x1,y1,v1,x2,y2,v2`. Here the scalar is a test voltage, not a measurement: for coordinates expressed in millimetres, the voltage in volts is `x + y/2`.

```sh
python3 examples/figure-stream/render.py examples/figure-stream/window-field.csv field.svg \
  --mathdraw ./target/release/mathdraw --kind triangles2d-vertex-scalar \
  --x-range 0 6 --x-unit mm --y-range 0 4 --y-unit mm --value-range 0 8 --value-unit V
```

![Six-by-four-millimetre field with diagonal voltage bands and an uncoloured square from x=2 to 4 mm and y=1 to 3 mm.](../../assets/figure-stream-window.svg)

Read the bands from the colour key: 0 to 8 V in 16 equal intervals gives 0.5 V per band. The voltage varies linearly within each triangle; the band colour denotes an interval, not the exact value at a point. Changing the colour scale changes the intervals, not the voltage. Grid lines still cross the blank square, but no triangle supplies a value there. If your solver stores one constant value per face instead, use `--kind triangles2d-scalar` and the [seven-column row layout](../../dev/FIGURE_STREAM.md#figure-descriptor-and-row-layout).

The worker receives binary rows in chunks and returns one completed PDF or SVG, not a live view. A producer such as lceda-connect can use it as a separate local process while keeping the 3D surface view, solver records and interactive probes in its own application.

## 1. Compiling & Running (Assuming `mathdraw` CLI Tools Are Installed)

The Haskell route uses a **background geometry daemon and Haskell client**: the daemon executes geometry, hidden-line removal, and PDF/SVG/GLB export, while your Haskell program describes the scene over a Unix socket.

This guide uses **Core RPC v15**. Importing `MathDraw.Plain` brings both the pen helpers and Core records into scope.

### Step 1: Verify your installation

```bash
mathdraw --check                 # Core: two daemon sessions + PDF/SVG/GLB; no Giac or GHC needed
mathdraw --check --profile haskell    # Also build and run the installed offline template
mathdraw --check --profile symbolic   # Also require working Giac
mathdraw --check --profile typeset    # Also compile a real LaTeX and Typst formula
mathdraw --check --profile animation  # Also encode/decode MDVA and wrap it as offline HTML
mathdraw --check --strict             # Full: all of the above
```

### Step 2: Start the daemon in Terminal 1

```bash
mathdraw daemon
```

By default the daemon listens on `/tmp/mathdraw-daemon.sock` (to use a custom socket, pass `mathdraw daemon --socket /tmp/my.sock` and set `export MATHDRAW_SOCKET=/tmp/my.sock` in your client terminal).

### Step 3: Create and run a drawing project in Terminal 2

Use a fresh `my-drawing` directory. The example assumes the default user prefix and v0.2.0. If you installed elsewhere, adjust `share`. Offline builds require GHC, Cabal and the Haskell dependencies, including `network`, to be available locally.

```bash
share="$HOME/.local/share/mathdraw/0.2.0"
cp -R "$share/template" my-drawing
cp -R "$share/haskell" my-drawing/mathdraw
cd my-drawing
cabal run --offline exe:mathdraw-example
```

### Step 4: Read the complete `Main.hs`

The command above runs this file from the installed template. Its only Cabal dependencies are `base` and `mathdraw`.

```haskell
module Main (main) where

import MathDraw.Plain
import System.Exit (die)

example :: Draw ()
example = do
  ball <- meshSphere defaultSphere { sphRadius = 1.0, sphUSegs = 24, sphVSegs = 12 }
  let mat   = defaultMaterial |> withShading Gouraud
      scene = meshNode ball mat defaultSilhouette
  page <- renderScene defaultView (Viewport 144.0 144.0) scene
  pdf "sphere.pdf" page
  shipoutSvg "sphere.svg" defaultSvgSpec page
  shipoutGlb "sphere.glb" scene

main :: IO ()
main = runMathDrawDefault example >>= either (die . show) pure
```

Look for `sphere.pdf`, `sphere.svg`, and `sphere.glb` in the project directory. `meshSphere` creates the mesh in the drawing session. `meshNode` places it in a `Scene3D`. `renderScene` returns the `Box2D` used by the 2D exports, while `shipoutGlb` takes the 3D scene directly.

Open the SVG in a browser. In Gouraud mode, SVG uses the mean color of each source triangle. PDF interpolates vertex colors within triangles. See [file size and visual checks](../../dev/SVG.md).

`runMathDrawDefault` comes from `MathDraw.Plain`. It reads `MATHDRAW_SOCKET` and defaults to `/tmp/mathdraw-daemon.sock`. The Core entry point `runMathDraw` takes the socket path explicitly. `main` runs the `Draw` action in that session and reports a `Left` result with a nonzero exit status.

---

## 2. How to Choose and Read the Documentation

Choose a Haskell interface by task. The starter project depends on `mathdraw`, which provides Core and Plain. The [Lab modules](../../../lab/API_REFERENCE.md) live in the separate `mathdraw-lab` package.

To use Picture without a checkout, unpack `mathdraw-lab-<runtime-version>-source.tar.gz` from the same SHA256SUMS in a writable directory. With the installed engine on PATH, GHC, Cabal and `network` available, run `lab/scripts/mathdraw-lab saddle_xy.hs -o saddle.svg` there. The runner uses qpdf for PDF publication. The runtime archive by itself does not install Lab.

| Level | Frontend | Role |
| --- | --- | --- |
| 1 | `MathDraw.Core` | Primitive operations, records and explicit export policies, including `defaultSvgSpec` |
| 2 | `MathDraw.Plain` | Functional composition (`\|>`, `default*`, `with*`) and general 2D/3D drawing |
| 3 | `MathDraw.Lab` (`Figure` + Libraries) | Multi-panel layouts, publication themes, Euclidean/hyperbolic geometry, constraint solver & Wu prover, sketching |
| 4 | `MathDraw.Lab.Picture` (`Picture` + Libraries) | TikZ-inspired, type-safe declarative EDSL (`picture3d`, `picture2d`, `canvas2d`); user scripts need zero `LANGUAGE` pragmas (extensions stay inside the library) |

Pick the manual that matches what you need:

| Your Goal | Which Document to Open |
| --- | --- |
| First-time setup and end-to-end 2D / 3D walkthroughs | This guide (`QUICKSTART.md`) |
| Everyday drawing helpers, canonical defaults (`default*`), pipe modifiers (`with*`), and 3D vector/matrix math | [`PLAIN.md`](PLAIN.md) |
| Textbook/paper diagram idioms and gotchas (orthographic cameras, centered labels, oblique planes, winding) | [`COOKBOOK.md`](COOKBOOK.md) |
| Low-level irreducible primitives, **complete record field lists**, and **enum constructors used in drawing** | [`PRIMITIVES.md`](PRIMITIVES.md) |
| Symbolic computation via Giac CAS or protocol details | [`CAS_ADAPTER.md`](../../dev/CAS_ADAPTER.md) |
| Rust kernel, hidden-line removal (HLR), and exporter internals | [`ARCHITECTURE.md`](../../dev/ARCHITECTURE.md) |

[Plain/Core symbol index](SYMBOLS.md) lists the signatures and import locations of helpers used in this guide.

### Reuse a curve rather than rebuilding its axes

[RelaxationCurves.hs](../../../lab/demos/RelaxationCurves.hs) compares normalized amplitudes $A/A_0 = \exp(-t/\tau)$ at two time constants. The helper fixes the sampling domain and equation; its caller chooses the time constant in seconds and the legend text.

```haskell
decay :: Double -> String -> Pic2D ()
decay tau name =
  plot [domain (0, 3), legendLabel name] (\t -> exp (-t / tau))
```

The file calls `decay 0.5 "0.5 s"` and `decay 1.0 "1.0 s"` inside one `picture2d`, so both curves share the axes. No custom primitive or protocol change is needed. A more elaborate [3D example](../../../lab/demos/PictureShowcase.hs) reuses one scene with different drawing styles.

From a checkout, run:

```sh
lab/scripts/mathdraw-lab lab/demos/RelaxationCurves.hs -o decay.svg --receipt
```

Open the SVG. Both curves should start at 1; at 1 s the value for the shorter time constant is about 0.135, against 0.368 for the longer one. Those checks follow from the equation, not from the renderer. To check a transferred file, pass the digest from the publication receipt to the [artifact inspector](../../dev/AGENT_ARTIFACTS.md). It checks file identity and structure; it does not check the model, sampling or labels.

### 2.1 How to Read Function Signatures & Parameter Docs

In Haskell type signatures, `->` separates each input parameter, and the **last type is the return value**. For example, in the Core reference:

```haskell
renderScene :: ViewSpec -> Viewport -> Scene3D -> Draw Box2D
```

Read this from left to right:
1. 1st argument: `ViewSpec` (camera, lighting, render mode, and optional tuning);
2. 2nd argument: `Viewport` (canvas width and height in PostScript points `pt`);
3. 3rd argument: `Scene3D` (3D meshes, curves, labels, markers, and/or 2D overlays);
4. Return value: `Draw Box2D` — an action inside a `Draw` session that produces a 2D layout box (`Box2D`), which you can arrange (`hcatSep`, `vcatSep`) or export (`shipoutPdf`, `shipoutSvg`).

Pure modifiers always place the **configuration value first** and the **target record last**:

```haskell
withShading :: ShadingMode -> MaterialSpec -> MaterialSpec
```

This order is designed for the pipe operator `|>` (which feeds the left-hand value into the right-hand function), letting you chain settings top-to-bottom:

```haskell
let mat = defaultMaterial
      |> withBaseColor white
      |> withSpecular 0.26
      |> withShading Gouraud
```

`Maybe a` accepts `Just value` or `Nothing`. Check the field’s contract. For example, `viewTuning = Nothing` selects daemon defaults, while `matMeshEdge = Nothing` omits mesh edge strokes.

### 2.2 How to Discover All Available Options (Constructors & Record Fields)

When you see a parameter type such as `ShadingMode`, `PathCmd`, or `MaterialSpec` and want to know **every valid option it accepts**, search for its `data` declaration in [`PRIMITIVES.md`](PRIMITIVES.md) (or `haskell/src/MathDraw/Core/Types.hs`):

- **Sum types (enums)**: each capitalized name separated by `|` is a valid **constructor**:
  ```haskell
  data ShadingMode = Faceted | Gouraud
  data PathCmd
    = MoveTo Pt2
    | LineTo Pt2
    | CubicTo Pt2 Pt2 Pt2
    | QuadTo Pt2 Pt2
    | ArcTo Double Double Double Bool Bool Pt2
    | ClosePath
  ```
  `withShading` accepts `Faceted` or `Gouraud`. The material field `matCelBands` controls stepped shading. Build 2D paths from constructors such as `MoveTo`, `LineTo`, `CubicTo` and `ClosePath`.
- **Record types**: the `{ ... }` block lists every field and its type. Rather than filling out every field by hand, start from a `default*` helper in `PLAIN` (`defaultMaterial`, `defaultView`, `defaultTuning`) and override only the fields you need using record update syntax:
  ```haskell
  let noBorder = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      glossy   = defaultMaterial { matShininess = 32.0 }
  ```

---

## 3. 2D graphics from paths to PDF and SVG

### 3.1 Start with a complete 2D program

In the project you copied in Section 1, save the code below as `FirstPlot.hs`. Add an executable stanza to `mathdraw-example.cabal`. `System.Directory` comes from `directory`, `System.Exit` from `base`, and the drawing functions from `mathdraw`.

```cabal
executable first-plot
  main-is: FirstPlot.hs
  default-language: Haskell2010
  build-depends: base >= 4.14 && < 5, directory, mathdraw
```

```haskell
module Main (main) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (die)

drawPlot :: Draw ()
drawPlot = do
  let blue = rgb 0.12 0.22 0.92
      axisGray = rgb 0.82 0.82 0.82
      axis = Path2DItem [MoveTo (16, 24), LineTo (160, 24)]
               Nothing FillNonZero (Just (strokeSolid axisGray 1.0))
      line = Path2DItem [MoveTo (16, 24), LineTo (146, 76)]
               Nothing FillNonZero (Just (strokeSolid (withAlpha 0.50 blue) 2.0))
      baseLayer = overlayFromPaths [axis]

  label <- assetText (defaultTextSpec { textSizePt = 10 }) black "y = 0.4x"
  let (wPt, hPt) = assetSizePt label
      stamp = StampedAsset2D 115 82 wPt hPt label Nothing
      topLayer = overlayFromNodes [OverlayPath line, OverlayStamp stamp]
      scene = mconcat [overlayNode baseLayer, overlayNode topLayer]
      view = defaultView
        { viewTuning = Just (defaultTuning { tunPanelBorderWidthPt = 0.0 }) }
  panel <- renderScene view (Viewport 180 108) scene
  pdf "review/first_plot.pdf" panel
  shipoutSvg "review/first_plot.svg" defaultSvgSpec panel

main :: IO ()
main = do
  createDirectoryIfMissing True "review"
  result <- runMathDrawDefault drawPlot
  either (die . show) pure result
```

Keep the daemon running, run `cabal run --offline exe:first-plot`, and open `review/first_plot.pdf` or `review/first_plot.svg`.

- `rgb` constructs a color and `withAlpha 0.50` makes it half transparent. `black` and `white` are Plain color constants. `strokeSolid` takes a color and line width. `defaultTextSpec` supplies text layout settings to `assetText`. See the [symbol index](SYMBOLS.md) for signatures.
- `StampedAsset2D x y width height asset color` takes the lower-left position, displayed size, asset, and optional color override, in that order. Positions and sizes use PostScript points (bp). `Nothing` keeps the asset color. Use `Just col` to override it. Here `assetSizePt` gives the label its natural size.
- `Overlay2DLayer clip clipRule opacity nodes` paints paths, stamps and groups in order. Plain’s `overlayFromNodes` uses no clip, nonzero winding and opacity 1. Use `overlayFromPaths` for path items only. In `Path2DItem cmds fill fillRule stroke`, the fill rule is independent of the layer clip rule.
- `Overlay2DLayer` has no `Monoid` instance. Use `overlayNode` on each layer and `mconcat` on the resulting `Scene3D` values. That preserves the layer order and separate clip paths. This example draws the vector base layer before the blue line and label in the top layer.
- `defaultView` supplies the view. Setting `tunPanelBorderWidthPt = 0` in `viewTuning` removes the panel border. The line starts at `(16, 24)`, the plot origin, and rises 52 bp over 130 bp. With the 14 bp page margin on each side, the 180 × 108 bp viewport yields a 208 × 136 bp page.
- `main` creates `review/` relative to the current directory before calling `runMathDrawDefault`. The `True` argument permits an existing directory and creates parents as needed.

#### Add a sharp triangle to the first plot

The original segments have free ends and no joins. To see the difference, put both definitions below after the imports and before `drawPlot` in `FirstPlot.hs`. Change `[axis]` to `[axis, triangle]` and run `cabal run --offline exe:first-plot` again.

```haskell
geometryPen :: StrokeStyle
geometryPen = (strokeSolid black 1.35)
  { strokeLineJoin = JoinMiter
  , strokeLineCap = CapButt
  , strokeMiterLimit = 20
  }

triangle :: Path2DItem
triangle = Path2DItem
  [MoveTo (20, 68), LineTo (20, 94), LineTo (92, 68), ClosePath]
  (Just (withAlpha 0.10 black))
  FillNonZero
  (Just geometryPen)
```

This example defines `geometryPen` and `triangle`. Plain supplies `strokeSolid` with round joins, round caps and a limit of 4. Core defines `StrokeStyle`, `LineJoin` and `LineCap`. Change `JoinMiter` to `JoinRound` or `JoinBevel` to compare corners. `ClosePath` also joins the seam. Replacing it with `LineTo (20, 68)` leaves two open ends. Try `CapButt`, `CapRound` and `CapSquare` there. Changing the pen leaves the vertices fixed. The miter limit is a dimensionless ratio.

The equivalent Core constructor is `StrokeStyle black 1.35 [] JoinMiter CapButt 20`, where `black` also comes from Plain. Use `assetPath [triangle]` in a `Draw` action for a reusable asset. For an SVG path string `d`, use `assetSvgPath defaultFlatten d Nothing (Just geometryPen)`. Plain's `defaultFlatten` equals `AssetFlattenSpec 10`. See [stroke geometry](PRIMITIVES.md#stroke-geometry).

### 3.2 Run the comprehensive 2D demo

Run the template's `Quickstart2DDemo.hs` to add grid lines, curve intersections, hatching, and three label alignments. The excerpts below trace the main flow. The full source includes all geometry helpers.

```sh
cabal run --offline exe:quickstart-2d-demo
```

![2D Quickstart Preview](../../assets/quickstart_2d.png)

### 3.3 Canvas & Coordinate Mapping

MathDraw's 2D overlay layer (`Overlay2DLayer`) uses PostScript points (`pt`) with `(0, 0)` at the bottom-left, `+X` right, and `+Y` up. We map the mathematical domain $[-8, 8]^2$ linearly onto a $360\,\text{pt} \times 360\,\text{pt}$ square viewport:

```haskell
canvasSize :: Double
canvasSize = 360.0

scalePt :: Double
scalePt = canvasSize / 16.0

toPt :: Pt2 -> Pt2
toPt (x, y) = ((x + 8.0) * scalePt, (y + 8.0) * scalePt)
```

The 360 bp viewport spans 5 in. In TeX, 1 in equals 72.27 pt. Use `360bp` or `5in` for the viewport at natural size. The exported page including margins is 388 × 388 bp.

With `toPt`, every curve and marker can be computed in mathematical coordinates and converted to `PathCmd` at the very end:

```haskell
polylineCmds :: [Pt2] -> [PathCmd]
polylineCmds []       = []
polylineCmds (p : ps) = MoveTo (toPt p) : map (LineTo . toPt) ps

polygonCmds :: [Pt2] -> [PathCmd]
polygonCmds [] = []
polygonCmds ps = polylineCmds ps ++ [ClosePath]

strokePath :: Color -> Double -> [Pt2] -> Path2DItem
strokePath col w pts = Path2DItem (polylineCmds pts) Nothing FillNonZero (Just (strokeSolid col w))

fillPolygon :: Color -> [Pt2] -> Path2DItem
fillPolygon col pts = Path2DItem (polygonCmds pts) (Just col) FillNonZero Nothing
```

### 3.4 Points: Markers, Transparency, and Labels

Point markers are small filled polygons whose radii are specified in `pt`, supporting any color and alpha (`withAlpha`):

```haskell
-- Filled circle marker with radius in pt
dotMarker :: Color -> Double -> Pt2 -> Path2DItem
dotMarker col radPt (mx, my) =
  let rMath = radPt / scalePt
      n = 24 :: Int
      pts = [ let a = 2.0 * pi * fromIntegral i / fromIntegral n
              in (mx + rMath * cos a, my + rMath * sin a)
            | i <- [0 .. n - 1] ]
  in fillPolygon col pts

-- Translucent square marker with half-size in pt
squareMarker :: Color -> Double -> Pt2 -> Path2DItem
squareMarker col halfPt (mx, my) =
  let h = halfPt / scalePt
  in fillPolygon col [(mx - h, my - h), (mx + h, my - h), (mx + h, my + h), (mx - h, my + h)]
```

Text annotations use the bundled-font helper `assetText` and are placed via `StampedAsset2D`:

In `buildDemo`, bind colors with `let` and text assets with `<-`. The `cm` and `em` in the strings are literal label text. Their actual anchors are `pA1 = (-4, 1.65)` and `pA2 = (-4, 4)` in plot coordinates.

```haskell
  let redCol  = rgb 0.92 0.10 0.10
      blueCol = rgb 0.12 0.22 0.92
      blueSoft = withAlpha 0.50 blueCol

  aO  <- assetText (defaultTextSpec { textSizePt = 9.5 }) black "O = (0, 0)"
  aA1 <- assetText (defaultTextSpec { textSizePt = 9.5 }) redCol "A1 = (-4cm, 4em)"
  aA2 <- assetText (defaultTextSpec { textSizePt = 9.5 }) blueCol "A2 = (-4cm, 4cm)"
```

> For mathematical typesetting, use `assetFormula FormulaLaTeX "$p_1$"` (requires LaTeX and dvisvgm) or `assetFormula FormulaTypst "$p_1$"` (requires Typst). These return an `Asset2D` you can place in an overlay.

### 3.5 Lines & Curves: Explicit, Parametric, and Numerical Intersections

1. **Straight lines**: pass two endpoints for the orange line $y = 2x + 1$ ($x \in [-3, 3]$) and the cyan line $y = -0.9x + 7$ ($x \in [-1, 7.6]$).
2. **Explicit functions & singularities**:
   - The green curve $y = x e^{-x}$ uses 320 uniform intervals on $[-1.5, 7.5]$, giving 321 points including the endpoints.
   - For $y = 3\sin(1/x)$, sample $[-7, -0.018]$ and $[0.018, 7.8]$ separately. Each branch uses 750 intervals (751 points). The gap avoids a spurious segment through zero. Uniform sampling can still miss oscillations near the gap.
3. The red ellipse $(7\sin t, 4\cos t)$ uses 240 segments on $[0, 2\pi]$ with coincident endpoints.
4. For each intersection choose an interval where the residual is continuous and its endpoint values have opposite signs. `bisectRoot` performs 50 bisections. The cyan line meets the orange line at $p_1$, the ellipse at $p_2,p_3$ and the oscillating curve at $p_4$. Two more intervals locate the orange line’s intersections with the ellipse.

```haskell
bisectRoot :: (Double -> Double) -> Double -> Double -> Double
bisectRoot f = go (50 :: Int)
  where
    go 0 a b = 0.5 * (a + b)
    go k a b =
      let m = 0.5 * (a + b)
      in if f a * f m <= 0.0 then go (k - 1) a m else go (k - 1) m b
```

### 3.6 Clipped Hatch Regions (`Overlay2DLayer`)

The first field of `Overlay2DLayer` (`overlayClip :: Maybe [PathCmd]`) provides native vector clipping:
- **Right black 45° diagonal hatch**: build a closed polygon from $y = xe^{-x}$ on $[2, 8]$ and the $x$-axis as `overlayClip`, then stroke parallel $+45^\circ$ lines inside the layer.
- **Left orange crosshatch**: build a closed polygon from $y = 3\sin(1/x)$ on $[-6, -2]$ and the $x$-axis as `overlayClip`, then stroke both $+45^\circ$ and $-45^\circ$ orange lines inside the layer.

### 3.7 Connect the helpers to the entry point

`buildDemo :: Draw ()` starts with pure Haskell geometry and calls `assetText` to create labels. `stampLeftOf` places a label to the left of its anchor, `stampAbove` centers it above, and `stampBelowRight` places it below and to the right. Each helper maps the anchor with `toPt` and computes the displayed width from the requested height and the `assetSizePt` aspect ratio.

The end of `buildDemo` below uses Plain’s constructors for the same layers as the template. `baseLayer` draws the grid and axes, then the two clipped hatch layers follow. `topLayer` adds curves, markers and text.

```haskell
  let labelStamps =
        [ stampBelowRight aO  9.5 black   (0.0, 0.0) 10.0 6.0
        , stampLeftOf     aA1 9.5 redCol  pA1        5.0
        , stampLeftOf     aA2 9.5 blueCol pA2        5.0
        , stampAbove      aP1 9.0 black   p1         4.0
        , stampAbove      aP2 9.0 black   p2         4.0
        , stampAbove      aP3 9.0 black   p3         4.0
        , stampAbove      aP4 9.0 black   p4         4.0
        ]

      baseLayer = overlayFromPaths (gridItems ++ axesItems)
      topLayer  = overlayFromNodes
        (map OverlayPath ([orangeLine, cyanLine, sinNeg, sinPos, expCurve, ellipseCurve] ++ pointItems)
          ++ map OverlayStamp labelStamps)

      scene = mconcat
        [ overlayNode baseLayer
        , overlayNode expHatchLayer
        , overlayNode sinHatchLayer
        , overlayNode topLayer
        ]

      vp = Viewport canvasSize canvasSize
      viewSpec = defaultView { viewTuning = Just (defaultTuning { tunPanelBorderWidthPt = 0.0 }) }

  panel <- renderScene viewSpec vp scene
  pdf "review/quickstart_2d_demo.pdf" panel
  shipoutSvg "review/quickstart_2d_demo.svg" defaultSvgSpec panel
```

These are the module header and entry points. Insert the geometry helpers and `buildDemo` between them as in the template. Cabal calls `main`. For interactive use, run `cabal repl exe:quickstart-2d-demo` and call `renderPreview`.

```haskell
module Main (main, renderPreview) where

import MathDraw.Plain
import System.Directory (createDirectoryIfMissing)
import System.Exit (exitFailure)

-- Geometry helpers and buildDemo are defined here in the full source.

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  res <- runMathDrawDefault buildDemo
  case res of
    Right () -> putStrLn "Rendered review/quickstart_2d_demo.pdf and .svg"
    Left err -> do
      putStrLn ("Quickstart2DDemo failed: " ++ show err)
      exitFailure

main :: IO ()
main = renderPreview
```

The `quickstart-2d-demo` target already depends on `directory`. The same target works from the repository root. See the complete [Quickstart2DDemo.hs](../../../examples/plain/haskell/Quickstart2DDemo.hs).

---

## 4. Part 2: 3D Graphics (Surfaces → Solids: Chmutov Algebraic Surfaces)

The three panels in `ChmutovSurfaceDemo.hs` show degrees $d = 4, 6, 8$. We sample an implicit surface, compute analytical normals and use Gouraud shading with a height-based palette.

Run `ChmutovSurfaceDemo.hs` from the installed template. It writes `review/chmutov_surface_demo.pdf` and `review/chmutov_surface_demo.svg`. The target declares `directory` and `filepath`. `Control.Exception` and `System.Exit` come from `base`.

```sh
cabal run --offline exe:chmutov-surface-demo
```

![Chmutov Surfaces Preview](../../assets/quickstart_3d.png)

### 4.1 The equation used in the example

The demo uses Banchoff’s smooth even-degree family inspired by Chmutov, shown in [MathWorld, equation (8)](https://mathworld.wolfram.com/ChmutovSurface.html). Equation (1) on that page gives Chmutov’s original construction with singularities. With $T_d$ the Chebyshev polynomial of the first kind, the demo draws the zero set

$$f_d(x,y,z) = T_d(x) + T_d(y) + T_d(z) = 0$$

Both $T_d(t)$ and its exact derivative $T_d'(t)$ follow simple three-term recurrences:

$$T_0(t) = 1,\quad T_1(t) = t,\quad T_{n+1}(t) = 2t\,T_n(t) - T_{n-1}(t)$$

$$T_0'(t) = 0,\quad T_1'(t) = 1,\quad T_{n+1}'(t) = 2T_n(t) + 2t\,T_n'(t) - T_{n-1}'(t)$$

For even $d$, $T_d(t)\geq -1$ everywhere. Therefore $f_d\leq0$ forces each summand to be at most 2. Outside $[-1,1]$ we have $T_d(t)=\cosh(d\,\operatorname{arcosh}|t|)$, so each coordinate satisfies

$$|t| \leq x_{\max} = \cosh(\operatorname{arcosh}(2)/d).$$

| $d$ | $T_d(t)$ | $x_{\max}$ (approx.) | Sampling half-width $b$ |
| --- | --- | --- | --- |
| 4 | $8t^4-8t^2+1$ | 1.055 | 1.16 |
| 6 | $32t^6-48t^4+18t^2-1$ | 1.024 | 1.10 |
| 8 | $128t^8-256t^6+160t^4-32t^2+1$ | 1.014 | 1.07 |

At each stationary point of $T_d$, the value is $+1$ or $-1$. Three such values cannot sum to zero, so $\nabla f_d$ never vanishes on the surface. For the solid $f_d\leq0$, the outward unit normal is

$$\mathbf{n}(x,y,z) = \frac{\nabla f_d}{\|\nabla f_d\|} = \frac{(T_d'(x),\,T_d'(y),\,T_d'(z))}{\sqrt{T_d'(x)^2 + T_d'(y)^2 + T_d'(z)^2}}.$$

### 4.2 Surfaces: Isosurface Extraction, Smooth Normals & Rainbow Coloring

`ChmutovSurfaceDemo.hs` turns the implicit equation into a triangle mesh with smooth normals in three steps:

1. Surface Nets averages edge crossings in each sign-changing cell on $[-b,b]^3$. The demo takes up to five Newton steps, clamping each update to a slightly expanded cell. The step before clamping is
   $$\mathbf{p} \leftarrow \mathbf{p} - \frac{f_d(\mathbf{p})}{\|\nabla f_d(\mathbf{p})\|^2}\nabla f_d(\mathbf{p})$$
   Small residuals or a small squared gradient stop the iteration early. The demo evaluates the unit normal at the resulting vertex.
2. **Consistent Outward Winding**: split each active-edge quad along its shorter diagonal and orient each triangle so $(p_b - p_a) \times (p_c - p_a)$ agrees with the outward vertex normals.
3. Normalize vertex height $z$ to $[0,1]$. Interpolate linearly between seven color stops (six intervals), from violet through blue, cyan, mint, amber and orange to red.

### 4.3 Solids: Mesh Import, Shading, Camera, and Multi-Panel Layout

After writing the smooth-normal `.obj` (`v` and `vn`) to a temporary file, a few lines of `MathDraw.Plain` import the solid, apply per-vertex rainbow colors, and render each panel:

**Note. `meshNode` returns a `Scene3D`. Use the `MeshNode` constructor when you need the record itself.**

```haskell
renderChmutovPanel :: Pt3 -> FilePath -> [(Double, Double, Double)] -> Draw Box2D
renderChmutovPanel camPos objPath faceColors = do
  -- 1. Preserve OBJ normals and scale the longest bounding-box edge to 2
  rawMesh     <- meshImport defaultMeshImport objPath
  -- 2. Attach per-vertex rainbow RGB colors
  coloredMesh <- meshSetVertexColors faceColors rawMesh
  -- 3. Set the base color, specular strength, shininess and shading
  let mat = defaultMaterial
        |> withBaseColor white
        |> withSpecular 0.26
        |> withShading Gouraud
        |> (\m -> m { matShininess = 32.0 })
      vp = Viewport 180.0 165.0
      noBorder = defaultTuning { tunPanelBorderWidthPt = 0.0 }
      -- 4. Symmetric 3/4 camera, bright front-top lighting, borderless panel
      viewSpec = (defaultView
        |> withCamera (CameraSpec camPos (0.0, 0.0, 0.0) 24.0 Nothing Nothing Nothing)
        |> withLighting (LightingSpec (2.2, 2.0, 2.2) 0.58 0.44))
        { viewTuning = Just noBorder }
  -- 5. Render to Box2D (noSilhouette omits dark outlines for a pure glossy look)
  renderScene viewSpec vp (meshNode coloredMesh mat noSilhouette)
```

### 4.4 From temporary meshes to a complete page

`renderPreview` creates `review/` before generating OBJ files for the three degrees. `writeChmutovObj` writes vertices, analytical normals, and faces, and returns colors in triangle-corner order. `buildDemo` imports and renders the three meshes in the same session, lays the boxes side by side with `hcatSep 36.0`, and writes PDF and SVG. `finally` removes the temporary OBJ files when the drawing session ends.

```haskell
buildDemo :: [(Pt3, FilePath, [(Double, Double, Double)])] -> Draw ()
buildDemo specs = do
  panels <- mapM (\(cam, p, cols) -> renderChmutovPanel cam p cols) specs
  let page = hcatSep 36.0 panels
  pdf "review/chmutov_surface_demo.pdf" page
  shipoutSvg "review/chmutov_surface_demo.svg" defaultSvgSpec page

renderPreview :: IO ()
renderPreview = do
  createDirectoryIfMissing True "review"
  tmpDir <- getTemporaryDirectory
  let objSpecs =
        [ (4, 34, 1.16, (5.2, 5.2, 2.95), tmpDir </> "mathdraw_chmutov_d4.obj")
        , (6, 44, 1.10, (5.2, 5.2, 3.10), tmpDir </> "mathdraw_chmutov_d6.obj")
        , (8, 54, 1.07, (5.2, 5.2, 3.25), tmpDir </> "mathdraw_chmutov_d8.obj")
        ]
      cleanup = mapM_ (\(_, _, _, _, p) -> removeFile p) objSpecs
  loaded <- mapM (\(d, n, b, cam, p) -> do
    cols <- writeChmutovObj p d n b
    return (cam, p, cols)) objSpecs
  res <- runMathDrawDefault (buildDemo loaded) `finally` cleanup
  case res of
    Right () -> putStrLn "Rendered review/chmutov_surface_demo.pdf and .svg"
    Left err -> do
      putStrLn ("ChmutovSurfaceDemo failed: " ++ show err)
      exitFailure

main :: IO ()
main = renderPreview
```

See the full [ChmutovSurfaceDemo.hs](../../../examples/plain/haskell/ChmutovSurfaceDemo.hs).

---

## 5. Where to Go Next

- For `meshParamSurface`, `meshRevolve`, `meshSweep`, `meshBool` and `wrapOnto`, see [Core primitives](PRIMITIVES.md).
- For sampling helpers, `silBoth` for mesh outlines and hidden pens on curves, see [Plain](PLAIN.md).
- For orthographic diagrams, dimensions and labels, see the [cookbook](COOKBOOK.md).

### Text and publication

In `MathDraw.Plain`, `assetText (defaultTextSpec { textSizePt = 12 }) black "AV"` transfers only the asset to its parent. Reuse a `shapeText` result for measurement, curves or multiple colors. At natural size, add the lower-left ink offset to the baseline when stamping. The default is 10 bp with standard kerning and ligatures. Missing glyphs fail explicitly. Spaces contribute to advance. Place separate lines on explicit baselines as in the [multiline example](../../../haskell/test/TextSpec.hs).

`pdf "plot.pdf" panel` prefers embedding and discards the success report. For auditing, use `report <- shipoutPdf "plot.pdf" (PdfSpec PdfRequireEmbedded Nothing) panel`. See [text runs and PDF policy](PRIMITIVES.md#text-runs-and-pdf-policy).
