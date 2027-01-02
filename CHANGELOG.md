# Changelog

All notable changes to **MathDraw** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `wrap_text` / `FontInstance::wrap` in `mathdraw-core` (exposed via Core RPC v15 `WrapText`, `MathDraw.Core.wrapText`, and `MathDraw.Plain` helpers `defaultParagraph`, `stampWrappedLine`, `overlayWrappedText`, `wrappedTextStamps`) for automatic plain-text paragraph wrapping with UAX #14 line breaking (`unicode-linebreak`), optional TeX Liang English hyphenation (`hypher`), scale-normalized SMAWK `OptimalFit` with strict `max_width_pt` enforcement (`FirstFit` fallback on breakable overflow), font-native line height (`ascent - descent + line_gap`), and TeX-style blank-line collapsing. [WrapText demo](examples/plain/haskell/WrapTextDemo.hs)

### Changed

- Bumped `CORE_RPC_VERSION` from 14 to 15 across `mathdraw-daemon`, `MathDraw.Core.Session`, `scripts/text_audit/session.py`, and bilingual manuals (`docs/manual/{en,zh-CN}/`, `docs/dev/ARCHITECTURE.md`, `README.md`).

## [0.2.0] - 2026-12-30

### Added

- `MathDraw.Lab.Picture` provides a TikZ-inspired declarative EDSL with zero `LANGUAGE` pragmas in user scripts across `picture3d`, `picture2d`, and the axis-free `canvas2d` (`draw2d`, `circle`, `arc`, `polygon`, `dot2d`, `label2d`). Scoped options validate primitive compatibility at compile time via custom `TypeError` hints, and presets (`penAndWash`, `engraving`, `sketchOnly`, `compactIso`, `handDrawn`) apply `transformBox` and `sketchOverlay` directly. [3D showcase](lab/demos/PictureShowcase.hs), [2D monograph replica](lab/demos/Picture2DReplica.hs), [free 2D canvas demo](lab/demos/PictureCanvasDemo.hs)


### Changed

- Aligned Rust packages at 0.2.0 and the Haskell library, Lab and examples at 0.2.0.0. Core RPC stays at v14 and CAS at v2.
- Rust display sinks propagate export failures through `DisplaySink::Error: From<RenderError>`. `RecordingSink` uses `RenderError`, which now includes text and invalid raster errors.

- Unified visibility workspace budget naming to `visibility_budget` (`VISIBILITY_BUDGET_DEFAULT` in Rust, `tunVisibilityBudget` / `visibilityBudgetDefault` in Haskell, wire key `"visibility_budget"` in Core RPC v14; byte units, default 512 MiB) to align with `withTransformBudget`.
- Reorganized documentation into bilingual `docs/manual/{en,zh-CN}/` (English default) and pure-English `docs/dev/`, updated `README.md` with a 5×4 gallery and four-tier frontend guide, and documented the multi-`MoveTo` brush convention.
- Lab sketches regularized regions, shaped runs and math formulas as overlay nodes. `sketchRegion` clips full hatch strokes, `sketchText` preserves text metrics for both `PerGlyph` and `JoinedRun`, and `sketchFormula` keeps the layout of vector formula parts. [Sketch examples](lab/demos/SketchShowcase.hs)
- `TriMesh3D` shares an `Arc<MeshGeometry>` across colour variants. Geometry edits use copy-on-write. The cache tracks retained buffers by capacity and counts each shared allocation once.
- `transformBox` applies ordered selections and edits to projected boxes. Each paint retains its input node, placement, role and pen. Lab can rewrite selected paths and bands in place, including inside clips and transparent groups. [Six projection examples](docs/dev/ARCHITECTURE.md#post-projection-transforms)
- Core RPC v14 runs a transform as one transaction with bounded workspace. The daemon publishes the result after all edits succeed. The CLI, Haskell client and daemon use the same protocol version.
- `shipoutSvg` takes an `SvgSpec`. Static exports keep their coordinate precision and RGB8 source colours. Animation frames can opt into bounded coordinate and colour errors. The 21-frame sphere eversion SVG occupies 2,078,946 bytes.
- MathDraw Lab uses `Constraint` for construction, local assumptions, numerical tests and proof goals. Proof results expose explicit premises, remaining nonzero conditions and the number of exceptional cases checked. [Lab geometry API](lab/API_REFERENCE.md#numerical-solving-conjectures-and-proofs)
- SVG and PDF use the same coverage calculation for opaque facets. SVG writes the visible sources, cancels shared edges of equal-colour regions, and reuses glyph outlines. Equal-colour facets at the same depth layer can share a path when their interiors are disjoint. Overlaps retain each application of opacity. [Measurements and references](docs/dev/SVG.md)
- Rust `write_vector_svg` returns `Result<String, RenderError>`. SVG, PDF and contour extraction apply the scene's visibility workspace budget before allocating the coverage index.
- Group PDF Type 4 gradients by their visible bounds while preserving the backing paint and the order of overlapping colours. Multi-colour layers apply the outer silhouette once to a Form XObject. Each Form lists the resources it uses.
- Refine the mesh used for edge sampling where neighbouring outlines or steep colour changes require it. Write coincident sampling and surface triangles once and omit shading resources for clips that collapse on the output grid.
- The 146-page compendium occupies 42,641,273 bytes. Its 137 matched pages decreased from 43,860,324 to 41,830,183 bytes. [Measurements and rendering conditions](docs/dev/ARCHITECTURE.md#performance-baseline)

### Fixed

- Enforced the daemon transform limit for every client budget. Invalid resource references cancel only the current scope's pending transform. Both command help texts list the limit.
- Charged partial overlap partitions and their output fragments to the visibility workspace. Degenerate rim segments use the distance to their endpoint. Translucent sheets build grid clips only for sides that draw grid strokes.
- Applied each overlay clip rule once, including image stamps. SVG and animation retain both polygon sides and accept empty batches. Exporters report malformed images and glyphs and PDF preserves the first error.
- Published SVG and GLB files atomically and kept routine CAS diagnostics out of unprofiled runs.

- `09-gouraud-800-2048` fits the default 512 MiB cache with 331.85 MiB charged for its two meshes and panel. The PDF matches the reference byte for byte. Stress reports record the largest observed sum of owned and shared bytes in `metrics.cache_peak_bytes`.
- Zero jitter and roughness preserve glyph placement. Joined runs merge ink before outlining, so different descenders no longer pull cursive joins apart.
- `sketchEuclid` preserves the solid tip of `mapArrow` as an annotation. The shaft follows the selected pen and ordinary filled triangles still receive the chosen hatch pattern.
- Path edits respect occlusion boundaries and preserve dash phase. Hatching handles holes, nested islands and the full height of the selected region.
- Check exact signs and re-evaluate the original equations where a polynomial multiplier vanishes. Euler and Simson now pass under the noncollinearity assumption, including right triangles. Fixed numerical inputs retain their supplied values.
- Keep dense SVG meshes opaque at reduced zoom and clip each multicolour surface to its outline. Preserve subpath origins and local references when packing SMIL animation frames.
- Preserve narrow rings that still cover an area after PDF coordinate quantization. Regression checks cover empty clips, thin rings, edge colours, and overlapping translucent surfaces.
- Reduce redraw work on the sphere-eversion frame `s35`. Five-run median draw time at 1,976 pixels went from 559.26 to 358.95 ms in MuPDF and from 678.23 to 291.86 ms in PDFium, against the previous build. [Measurement scope](docs/dev/ARCHITECTURE.md#performance-baseline)

## \[0.1.0\] - 2026-12-25

Initial public open-source release under **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**.

### Core Architecture & Stability Tiers

* **Rust geometry & rendering engine (`crates/`)**: `mathdraw-core`, `mathdraw-export`, `mathdraw-daemon`, and `mathdraw-cas-worker` (Giac CAS Protocol v2).
* **Pure Haskell2010 frontend (`haskell/`)**: zero `LANGUAGE` extensions, cleanly split into:
  * **`MathDraw.Core`** (with `MathDraw.Core.Tuning` & `MathDraw.Core.Dual`): microkernel for drawing over Core RPC.
  * **`MathDraw.Plain`**: daily format library with `default*` records, `(|>)` pipeline modifiers, 3D linear algebra, and 2D box layout combinators (stable baseline).
* **High-level domain extensions (`lab/`, `MathDraw.Lab.*`)**: faster-iterating experimental layer covering publication themes, Euclidean constructions, declarative geometric solving, symbolic theorem proving, and typography studies.

### 3D Geometry, Visibility & Vector Export

* **Surfaces, SSI & CSG**: parametric surfaces, 3D scalar-field isosurfaces (`meshFromField3D`), first-order automatic differentiation, surface-surface intersection (SSI) with optional Giac singularity hints, Manifold-backed 3D boolean operations, and watertight `meshSplit` (`PlaneCutter`, `MeshCutter`, `ImplicitCutter`).
* **Exact HLR & Shading**: analytical/mesh hidden-line removal, silhouette & crease extraction with configurable tuning (`TuningSpec`), vector contour bands, and PDF `/ShadingType 4` Gouraud shading with vector contour clipping.
* **2D Regions & Strokes**: `Region2` boolean operations, scalar-field sublevel sets (`regionFromField`), exact cubic Bézier curves, configurable joins/caps/miter limits, and UV decals (`wrapOnto`) onto 3D surfaces.
* **Multi-format Output**: pure-vector PDF 1.7 (with subsetted OpenType fonts via Rustybuzz + `subsetter`, supporting LTR/RTL bidirectional text), SVG, and interactive 3D GLB export.
* **Formula Integration**: optional LaTeX (`dvisvgm`) and Typst formula backends with graceful degradation when external tools are absent.

### Offline Vector Animation

* **MDVA v1.1**: streaming binary vector animation format (`shipoutMdva` / `shipoutRigMdva`) with standalone single-file offline HTML player (`mathdraw wrap-html`), supporting Gouraud shading, reference-frame deltas, and parallel frame rendering.
* **Prepared-Scene Rendering**: `prepareScene` / `renderPreparedFrame` with per-frame scope reclamation for both single-file SMIL SVG loops and offline SVG/MP4 frame sequences.

### MathDraw.Lab Highlights

* **`MathDraw.Lab.Theme`**: composable two-layer publication themes (`themeTextbook`, `themeMonograph`, `themeScientific`) and `PlotChrome`.
* **`MathDraw.Lab.Euclid` & `euAutoLabels`**: ruler-and-compass / inversive / hyperbolic geometry DSL with zero-hint automatic label placement (verified on dense 33- and 50-label diagrams).
* **`MathDraw.Lab.GeometricScene`**: declarative geometric constraint solver, `RandomInstance` sampling, `FindGeometricConjectures`, and pure-Haskell Wu's method automated theorem prover.
* **Typography & Bidi Studies**: curved path text, variable fonts, 3D extruded/wrapped glyphs, region-aware typesetting, and Chinese + Arabic (RTL) + English mixed paragraphs.

### Packaging, Documentation & Review Suite

* Complete bilingual (`zh-CN` / `en`) manuals: `QUICKSTART`, `COOKBOOK`, `PRIMITIVES`, `PLAIN`, `CAS_ADAPTER`, `ARCHITECTURE`, `ROADMAP`, and `lab/API_REFERENCE.md`.
* Reproducible Linux x86-64 release packaging (`scripts/package_release.py` + `packaging/install.py` + `mathdraw --check`).
* Bookmarked 7-category review compendium generator (`scripts/assemble_review.py --run --strict`, 112 PDFs / 112 pages).

### Known Boundaries

* **Platform target**: packaged release scripts and binaries currently target Linux x86-64.
* **PDF viewer behaviour** depends on antialiasing and zoom. See [Type 4 rendering measurements](docs/dev/PDF_TYPE4.md).
* **Formula text copy-paste**: `rtex`-rendered formula glyphs embed cleanly for display, while `ToUnicode` / `ActualText` mapping for clipboard copy is planned for a future release.
* **Scope**: MathDraw focuses on vector publication and MDVA vector animation rather than raster video encoding optimization.
