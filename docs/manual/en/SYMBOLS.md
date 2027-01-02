# Plain / Core Symbol Index

For everyday drawing, `import MathDraw.Plain`. It re-exports `MathDraw.Core`, `MathDraw.Core.Tuning`, and `MathDraw.Core.Dual`, and provides the helpers below. **All symbols in this table are defined by `MathDraw.Plain`, not `MathDraw.Core`.** For Core types and primitives, see [Core Primitives Reference](PRIMITIVES.md) ([中文](../zh-CN/PRIMITIVES.md)).

| Symbol | Signature | Purpose |
| --- | --- | --- |
| `runMathDrawDefault` | `Draw a -> IO (Either DrawError a)` | Run a session using `MATHDRAW_SOCKET` or `/tmp/mathdraw-daemon.sock`. |
| `transformLines` | `RdoProfile -> RdoProfile -> BoxTransform` | Simplify mesh/curve paths and outlines with separate error budgets. |
| `transformCompact`, `transformBalanced` | `BoxTransform` | Combine color banding with path simplification. |
| `transformContours` | `Int -> StrokeStyle -> BoxTransform` | Extract luminance contours and simplify strokes. |
| `animationSvgSpec` | `SvgSpec` | Animation SVG tolerance: 0.075 pt mesh error, 2 RGB8 levels per channel. |
| `overlayNode` | `Overlay2DLayer -> Scene3D` | Wrap a standalone 2D overlay layer as a `Scene3D`. |
| `rgb` | `Double -> Double -> Double -> Color` | Construct an opaque sRGB color. |
| `withAlpha` | `Double -> Color -> Color` | Set color alpha in `[0, 1]`. |
| `strokeSolid` | `Color -> Double -> StrokeStyle` | Solid stroke with given color and width in PostScript points (`pt`). |
| `black`, `white` | `Color` | Opaque black and white. |
| `defaultView` | `ViewSpec` | Default camera, lighting, and render settings. |
| `defaultTuning` | `TuningSpec` | Default tuning record (including `tunVisibilityBudget = 536870912` bytes). |
| `defaultMaterial` | `MaterialSpec` | Default mesh material. |
| `defaultTextSpec` | `TextSpec` | Default layout options for `assetText`. |
| `assetText` | `TextSpec -> Color -> String -> Draw Asset2D` | Shape and build a single-run text asset. |
| `defaultParagraph` | `Double -> ParagraphSpec` | Default `wrapText` paragraph options (`AlignLeft`, `1.0`, `6.0`, `WrapOptimalFit`, `True`). |
| `stampWrappedLine` | `Color -> Pt2 -> WrappedLine -> Draw (Maybe StampedAsset2D)` | Rasterize one wrapped line at a block origin with ink-origin compensation. |
| `overlayWrappedText` | `Color -> Pt2 -> WrappedText -> Draw Overlay2DLayer` | Build an overlay layer from all shaped lines of a `WrappedText`. |
| `wrappedTextStamps` | `TextSpec -> ParagraphSpec -> Color -> Pt2 -> String -> Draw (ParagraphMetrics, [StampedAsset2D])` | Wrap text inside a lexical scope and return paragraph metrics with baseline-aligned stamps. |
| `defaultPdfSpec` | `PdfSpec` | `PdfSpec PdfPreferEmbedded Nothing`. |
| `pdf` | `FilePath -> Box2D -> Draw ()` | Export PDF and discard the `PdfReport`. |
| `hcatSep` | `Double -> [Box2D] -> Box2D` | Lay out boxes horizontally with a gap in `pt`. |
| `meshNode` | `Mesh3D -> MaterialSpec -> SilhouetteSpec -> Scene3D` | Build a `Scene3D` containing one mesh node. |
| `noSilhouette` | `SilhouetteSpec` | Disable both visible and hidden outlines. |
| `defaultRevolve` | `RevolveSpec` | Default revolve options (`revolveClampFull = True`, `revolveClosedV = False`, `revolveCapEnds = False`). |
| `extrudeAsset` | `ExtrudeSpec -> Double -> Asset2D -> Draw Mesh3D` | Extrude a vector asset via `regionFromAsset` and `meshExtrude`. |

- `StrokeStyle`, `LineJoin`, and `LineCap` are defined in `MathDraw.Core` and re-exported by `MathDraw.Plain`. `strokeSolid` defaults to `JoinRound`, `CapRound`, and miter limit `4`. See [Strokes, Silhouettes & Scene Node Builders](PLAIN.md#25-strokes-silhouettes--scene-node-builders).
- **`meshNode` returns `Scene3D`.** `MeshNode` is the Core record constructor (`MeshNode mesh transform material silhouette`), placed in `sceneMeshes` when building scenes manually.
- **`Overlay2DLayer` has no `Monoid` instance.** Compose layers via `mconcat (map overlayNode layers)` (preserving list order and per-layer clips), or assign the ordered list directly to `sceneOverlays2d`.

[Plain Reference](PLAIN.md) ([中文](../zh-CN/PLAIN.md)) · [Quickstart](QUICKSTART.md) ([中文](../zh-CN/QUICKSTART.md)) · [中文版](../zh-CN/SYMBOLS.md)
