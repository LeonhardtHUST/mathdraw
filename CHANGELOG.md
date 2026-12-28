# Changelog

All notable changes to **MathDraw** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- MathDraw Lab uses `Constraint` for construction, local assumptions, numerical tests and proof goals. Proof results expose explicit premises, remaining nonzero conditions and the number of exceptional cases checked. [Lab geometry API](lab/API_REFERENCE.md#数值解候选命题和证明)
- SVG and PDF use the same coverage calculation for opaque facets. SVG writes the visible sources, cancels shared edges of equal-colour regions, and reuses glyph outlines. Consecutive translucent paths inherit ink while retaining their individual paint operations. [Measurements and references](docs/SVG.md)
- Rust `write_vector_svg` returns `Result<String, RenderError>`. SVG, PDF and contour extraction apply the scene's visibility workspace budget before allocating the coverage index.
- Group PDF Type 4 gradients by their visible bounds while preserving the backing paint and the order of overlapping colours. Multi-colour layers apply the outer silhouette once to a Form XObject. Each Form lists the resources it uses.
- Refine the mesh used for edge sampling where neighbouring outlines or steep colour changes require it. Write coincident sampling and surface triangles once and omit shading resources for clips that collapse on the output grid.
- The reviewed compendium contains 132 pages and 101 bookmarks and occupies 41,812,395 bytes, 13.76% less than the previous 132-page build. With the same contents as the 119-page release compendium, it is 39.60% smaller. [Architecture and performance record](docs/ARCHITECTURE.md#性能基线)

### Fixed

- Check exact signs and re-evaluate the original equations where a polynomial multiplier vanishes. Euler and Simson now pass under the noncollinearity assumption, including right triangles. Fixed numerical inputs retain their supplied values.
- Keep dense SVG meshes opaque at reduced zoom and clip each multicolour surface to its outline. Preserve subpath origins and local references when packing SMIL animation frames.
- Preserve narrow rings that still cover an area after PDF coordinate quantization. Regression checks cover empty clips, thin rings, edge colours, and overlapping translucent surfaces.
- Reduce redraw work on the sphere-eversion frame `s35`. Five-run median draw time at 1,976 pixels went from 559.26 to 358.95 ms in MuPDF and from 678.23 to 291.86 ms in PDFium, against the previous build. [Measurement scope](docs/ARCHITECTURE.md#性能基线)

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
* **Exact HLR & Shading**: analytical/mesh hidden-line removal, silhouette & crease extraction with configurable tuning (`TuningSpec`), `TriIsoBands` vector contour bands, and PDF `/ShadingType 4` Gouraud shading with vector contour clipping.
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
* **PDF viewer behaviour** depends on antialiasing and zoom. See [Type 4 rendering measurements](docs/PDF_TYPE4.md).
* **Formula text copy-paste**: `rtex`-rendered formula glyphs embed cleanly for display, while `ToUnicode` / `ActualText` mapping for clipboard copy is planned for a future release.
* **Scope**: MathDraw focuses on vector publication and MDVA vector animation rather than raster video encoding optimization.