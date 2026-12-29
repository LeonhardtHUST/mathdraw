# MathDraw Roadmap

This document outlines planned directions for MathDraw alongside the current scope of each area.

## 1. Publication Color & Cross-Viewer Verification

Plain text supports subsetted font embedding and outline fallback, with automated readback via the internal PDF parser and Poppler; full cross-platform viewer verification remains per-platform ([text export audit](../../scripts/audits/check_text_exports.py)).

- **Copy/Extract for `rtex` Formulas**: `rtex` outputs embed font subsets and render accurately, but positioned glyphs lack reliable Unicode mappings for copy-paste. Future work will collect verifiable glyph-to-source mappings from the typesetting backend to emit PDF `ToUnicode` / `ActualText` and verify extraction ([formula backend records](../../lab/evidence/formula-backends.md)).
- **CMYK & Spot Colors**: Extend beyond sRGB (`Color`) to print-ready `DeviceCMYK` / ICC color spaces for academic monographs and print publishing.
- **Four-Viewer Compatibility Matrix**: Track dated verification across Adobe Acrobat, Chrome (PDFium), Apple Preview, and MuPDF covering:
  - Opening and zoom frame rates for million-triangle Type 4 meshes;
  - `0 w` hairline rendering across viewers and DPIs;
  - `W* n` even-odd clip consistency inside translucent `/Group` layers;
  - [x] **Type 4 silhouette and internal occlusion-seam antialiasing** (vector clipping for holes, crossing tubes, and cone-base jumps; shared shading resources). See [Architecture](ARCHITECTURE.md#regression-and-performance-records) and [PDF Type 4](PDF_TYPE4.md#reproducing-verification).
  - [x] **Crossing-surface occlusion and PDF size checks** ([visibility_red_green.rs](../../crates/mathdraw-export/tests/visibility_red_green.rs); 47 of 48 stress samples shrank, `21-six-hundred-cell` +5.39%, 119-page compendium −39.60%). See [Performance Baseline](ARCHITECTURE.md#performance-baseline).
  - [x] **Bounded Type 4 scanning and translucent shared edges** (`s35` visible-bounds batching: 1 scan/stream, expanded vertex reads 476.74 MB → 3.10 MB). See [PDF Type 4](PDF_TYPE4.md).
  - [x] **SVG size and first-paint optimization** (shared coverage, equal-color merging, glyph reuse; 116-page total −74.22%). See [SVG Browser Timings](SVG.md#browser-chrome).
- **Fractal & Implicit Field Zoom Boundary**: Static PDF viewers do not re-evaluate `/ShadingType 1` + `/FunctionType 4` dynamically on zoom (MuPDF reuses a fixed `256 × 256` mesh; Poppler hits recursion limits). Deep zooms are handled by explicit per-frame math-domain updates (`heatmap2d` / pixel layer replacement).

## 2. Elastic 2D Box Glue (TeX-Style)

- `Box2D` currently provides rigid struts (`strutX` / `strutY`) and composition (`hcat` / `vcat`).
- Planned: elastic glue (`glueX` / `glueY`, `hfil` / `hfill` / `vfil` / `vfill`) with natural width, stretch, and shrink, plus multi-panel baseline alignment and centered headers/captions.

## 3. Geometry, Rendering & Animation

- [ ] **Core 2D/3D Particle System (Deferred)**: Evaluate general primitives for batched particle data, spatial queries, visibility clipping, and weighted accumulation while keeping pure-vector output. Design notes and baselines live on branch `feat/particle` (`docs/mathdraw-particle-system-plan.md`).
- [ ] **`Ink::Edges` Polyline Merging (Deferred)**: In `crates/mathdraw-export/src/transform/view.rs`, dense parameter grids currently emit per-edge two-point pieces; future work can reconstruct continuous polylines along parameter lines and unoccluded connections when continuous strokes or lower RPC item counts are needed.
- [ ] **Lab Enhancements (Deferred)**: Configurable ink/thresholds for `hatchShadowWith` (`lab/src/MathDraw/Lab/Sketch.hs`), evaluating a standalone `MathDraw.Lab.Plot3D` vs. `MathDraw.Lab.Picture`, and 3D surface-region hatching (evaluating `wrapOnto` first).

### Post-Projection Rewriting & Sketching

- [x] `transformBox` selects projected ink by source, placement, role, and pen, composing line extraction, simplification, banding, and brush rewrites ([Post-Projection Transforms](ARCHITECTURE.md#post-projection-transforms)).
- [x] SVG shares coverage and source-facet mean color, merging disjoint same-layer translucent facets and supporting `SvgSpec` animation tolerances ([SVG Frames & Animations](SVG.md#frames-and-animations)).
- [x] Lab `sketchRegion`, `sketchText` (`PerGlyph` / `JoinedRun`), and `sketchFormula` ([Lab API](../../lab/API_REFERENCE.md)).
- [x] Full-size `09-gouraud-800-2048` shares geometry across color variants (~331.85 MiB inside the default 512 MiB cache; [Architecture](ARCHITECTURE.md#regression-and-performance-records)).

### 3.1 Prepared Scenes & Multi-Frame Export

Core supports `prepareScene`, persistent `MeshNodeId` handles, `measurePreparedFrame`, and `renderPreparedFrame`, updating camera, rigid poses, and materials per frame while reclaiming temporary frame panels via `withScope` ([Prepared Scenes](ARCHITECTURE.md#prepared-scenes-and-frame-output)). Animation targets offline export (LaTeX `animate` PDFs, single-file SMIL SVGs, FFmpeg MP4s, and MDVA v1.1 + standalone HTML Canvas player via `shipoutMdva` / `mathdraw wrap-html`).

- [x] **MDVA & HTML size for banded/mesh animations**: Shares visibility with PDF; 20-frame mug-to-torus Haskell MDVA/HTML within reference bounds ([Performance Baseline](ARCHITECTURE.md#performance-baseline)).
- **Lossless Compression Research**: Evaluate intra-batch polyline coordinate dictionaries, equal-color opaque triangle merging, band boundary extraction, separate color indices, and cross-frame topology reuse ([MDVA Encoding](ARCHITECTURE.md#mdva-design-and-encoding)).
- **Parallel Export & Queue Caps**: Add a byte cap and slow-first-frame peak-memory stress test for the daemon's out-of-order frame reorder queue.
- **Standalone Playback Experiments**: Independently evaluate ThorVG WebGPU/WebGL, multi-page PDF storyboards, and 2D dotLottie before deciding whether to integrate.

### 3.2 Arbitrary Surface & Polyhedron Unfolding

`unwrapUV` currently covers `SurfaceInstance` meshes with a `ChartDomain` and cannot express rigid polyhedron hinged nets or general non-parametric flattening (`meshPolyhedron` triangulates face rings and discards hinge topology). Planned: retain polygon face rings/half-edges for a rigid net family (`planNet` / `poseNet` / `net2d`) and separate acceptance for analytic developables, rigid polyhedron nets, and cut-seam surface parameterization.

### 3.3 2D Regions & Gradient Shading

- **Supported**: `Region2` unifies multi-island/holed point sets, sublevel sets (`regionFromField`), vector assets (`regionFromAsset`), path regularization (`regionFromPath`), booleans (`regionBool`), components, sign queries, and BVH signed distance. See the `colorFunction` matrix in [Core Primitives](../manual/en/PRIMITIVES.md).
- **Current Boundary**: Continuous interior `colorFunction` shading on an **arbitrary holed `Region2`** under a strict zero-raster PDF requirement is not yet native (`meshRegion` ear-clips boundaries without interior Steiner vertices); use `Region2` vector clipping with `assetPixels` (`pixelInterpolate = True`) for vector outlines + interpolated interior.

### 3.4 Dimension-Lifting Generalization & `Solid3`

Current `Mesh3D` represents both open surfaces and closed shells without a first-class certified `Solid3` type. Planned: an explicit `Solid3` boundary-representation contract (manifoldness, orientation, non-adjacent self-intersection, nested cavity hierarchy, signed volume) and an orthogonal dimension-lifting model (`extrude`, `revolve`, `sweep`, `loft`) across 0D/1D/2D/3D inputs while retaining specialized analytic paths.

### 3.5 Solid Splitting & Open-Surface Trimming

Closed-manifold splitting (`meshSplit` with `PlaneCutter`, `MeshCutter`, `ImplicitCutter`) is complete with paired zero-crack seam refinement. Future extension: trimming open meshes by open parametric surfaces using the existing SSI/intersection pipeline.

## 4. `MathDraw.Std` Format Layer

Independent of `MathDraw.Plain` (analogous to `LaTeX2e` vs. `plain.tex`), built directly over `MathDraw.Core`: structured `DrawErrorKind` matching, range-checked smart constructors for `Color`/`Mat4`, named-parameter wrappers for high-arity helpers, and graduation of proven Lab components (`FigureTheme`, `Euclid`, `GeometricScene`, `Picture`).

## 5. Geometry Kernel Performance

- [ ] Decide whether raw resources pinned by live scopes should have a hard admission limit ([core audit, finding 8](CORE_AUDIT.md)). The current LRU target permits pinned meshes and assets to exceed it. Any policy change needs approval and tests for a mesh larger than the target, cache hits in a second scope, shared geometry counted once, and reclamation after the last lease ends.

Explore screen-error-budget adaptive subdivision along 3D shared intersection seams (with paired remeshing) and read-only rendering proxies derived prior to clipping/BVH/HLR while keeping GLB and geometric query semantics pure.

- **Dense Extruded-Mesh & High-Overlap Visibility Optimization**: Profiled scenes such as `BidiTextExtrudeDemo` (19 extruded CJK/Latin/Arabic tokens, ~133.9k projected triangles stacked over large background plaques) currently generate ~28.9M 2D AABB overlap candidates (10.6M exact pair tests, 3.2M true overlaps), making face-order graph construction (`order_us`), dense crease-edge HLR (`outlines_us`), and per-region PDF Type 4 shading partitioning (`visit_coverage` / `shading_regions` / `shading_domain`) take ~2 minutes even in release builds. Planned follow-ups:
  - **Closed-solid back-face culling before face-pool insertion**: Cull guaranteed back-facing triangles of closed opaque solids (e.g., extruded bottom caps and rear sidewalls) prior to `face_pool` / `visit_coverage` construction when consistent outward winding is verified, cutting candidate overlap pairs and shading regions by >50%.
  - **Adaptive glyph-outline flattening & crease deduplication**: Allow screen-scale-aware or chord-bounded flattening before `meshExtrude` and prune coplanar/sub-pixel crease segments prior to HLR raycasting.


## 6. Symbolic Math & CAS

Core keeps expression evaluation and first-order AD independent of any CAS backend, while Protocol v2 supplies SSI singularities and symbolic differentiation. Future additions (typed Core symbolic primitives, exact normalized `Rational`, second-order AD / Hessian, and additional SymPy/SageMath/Wolfram adapters) will be added only as concrete publication-drawing use cases require them.
