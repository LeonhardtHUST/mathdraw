# PDF Type 4 Mesh Redraw Performance and Shared Edges

This document records the root causes, viewer source references, and reproducible benchmarks behind MathDraw's PDF Type 4 Gouraud shading exporter. For the parallel SVG pipeline, see [SVG Size, First Paint, and Zoom Performance](SVG.md).

## Why a Small File Can Zoom Slowly

Inspect how many times `sh` executes per page, not just disk size. One shading stream may be invoked under multiple clips. If decoded stream $i$ has $B_i$ bytes and is invoked $n_i$ times, $\sum_i B_i$ measures unique payload while $\sum_i n_i B_i$ measures total stream traversal work. Device clipping can skip entire objects, and actual latency also depends on pixel area, transparency groups, antialiasing, and viewer caches.

| Topic | Primary Reference | Relevance to MathDraw |
| --- | --- | --- |
| Type 4 record flags & coordinates | [PDF 32000-1, §8.7.4.5.5](https://opensource.adobe.com/dc-acrobat-sdk-docs/standards/pdfstandards/pdf/PDF32000_2008.pdf#page=197) | Flag 0 starts a free triangle; flags 1 and 2 reuse edges BC and AC of the previous triangle (matching both coordinates and color). Check quantization error against the actual `/Decode` array whenever stream bounds change. |
| MuPDF shading bounds | [`fz_draw_fill_shade`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c#L1523), [`fz_bound_mesh_type4567` / `fz_bound_shade`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/shade.c) | Intersects decode bounds, shading bbox, and device clip first; empty intersection skips shading. Packing distant regions into one bbox weakens this culling. |
| Triangle traversal | [MuPDF `fz_process_shade_type4`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/shade.c#L348), [PDFium `DrawFreeGouraudShading`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/render/cpdf_rendershading.cpp#424) | Both paths scan vertices sequentially; local `W* n` determines covered pixels without a random-access index into the stream. |
| Vertex reuse | Evans, Skiena, Varshney, [Stripe](https://www.cs.umd.edu/projects/gvil/papers/stripe.pdf); [meshoptimizer `stripifier.cpp`](https://raw.githubusercontent.com/zeux/meshoptimizer/master/src/stripifier.cpp) | Emits strips along shared edges; PDF only references two edges of the immediately preceding triangle. Reordering must preserve occlusion, edge colors, and alpha order. |
| Compression & decode cost | [libdeflate](https://github.com/ebiggers/libdeflate) & [Rust bindings](https://github.com/libdeflater/libdeflater) | Reuse one compressor across whole object streams; each object stays standard `FlateDecode`. Per-vertex PNG predictors add decode overhead and must be timed against raw decoded vertices. |

Reproducer: `sphere_eversion_sample_s35.pdf`. In initial profiling, MuPDF 1.28.7 took 16.15 s to redraw `4642abb` at 988 × 748 px vs. ~0.24 s for release compendium page 116:

| Sphere Eversion Frame (`s35`) | File Bytes | Transparency Groups | Type 4 Streams | `sh` Invocations | Max Calls / Stream | Unique Vertex Bytes | Expanded Vertex Bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Release page 116 | 2,932,063 | 28 | 28 | 28 | 1 | 8,957,250 | 8,957,250 |
| Regression sample `4642abb` | 2,641,726 | 154 | 154 | 1,804 | 173 | 6,497,160 | 476,744,620 |
| Full shading domain `1fb2e76` | 2,399,366 | 28 | 582 | 582 | 1 | 4,139,050 | 4,139,050 |
| Visible-bounds batching | 2,036,440 | 28 | 848 | 848 | 1 | 3,102,640 | 3,102,640 |

In `4642abb`, vertices were scanned 73.38× on average. Even at 1× per stream, batching distant color regions widens the clip box over empty space, forcing viewers to allocate larger clip masks and evaluate backing triangles across unused pixels. See [MuPDF `draw-device.c`](https://github.com/ArtifexSoftware/mupdf/blob/master/source/fitz/draw-device.c), [PDFium `GetShadingBBox`](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/core/fpdfapi/page/cpdf_streamcontentparser.cpp#85), and [PDF.js `_createMeshCanvas`](https://github.com/mozilla/pdf.js/blob/master/src/display/pattern_helper.js#L389-L521).

[`shading_regions.rs`](../../crates/mathdraw-core/src/visibility/shading_regions.rs) enforces overlap and backing-color precedence first, then groups regions by minimum visible bounding-box area expansion (similar to R-tree `ChooseLeaf`; see [Guttman 1984](https://www.cs.jhu.edu/~misha/ReadingSeminar/Papers/Guttman84.pdf#page=4) and [WebRender `batch.rs`](https://github.com/mozilla-firefox/firefox/blob/main/gfx/wr/webrender/src/batch.rs#L240-L376)). Outer silhouettes clip the Form XObject once while each region clips its own shading. Total clip-box area on `s35` fell from 10,074,648 to 4,506,831 pt². See [Performance Baseline](ARCHITECTURE.md#performance-baseline).

### Controlled Clip-Grouping Experiment

One gradient clipped to 64 disjoint diamonds (4 per group, 16 `sh` calls, 2 triangles/stream, identical 7,458 bytes on a 988 × 748 pt page). Summed clip-box areas: `16 × 536 × 406` (spread) vs. `16 × 176 × 136` pt² (local):

| Viewer (1,976 px wide) | Spread Grouping | Local Grouping | Runs |
| --- | ---: | ---: | ---: |
| MuPDF 1.28.7 | 84.81 ms | 11.70 ms | 9 |
| PDFium 153.0.7999.0 | 50.19 ms | 9.76 ms | 5 |

Across 0.125–4 px/pt, max single-channel pixel diff between the two files is MuPDF 1, PDFium 1, Ghostscript 0, Poppler 3. Run from the repository root:

```sh
audit_dir=target/type4-grouping
mkdir -p "$audit_dir"
cc -std=c11 -O2 scripts/audits/render_pdf_crop.c -lmupdf -o "$audit_dir/render"
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o "$audit_dir/benchmark_pdf"
python3 -B scripts/audits/type4_grouping_fixture.py "$audit_dir"
qpdf --check "$audit_dir/spread.pdf"
qpdf --check "$audit_dir/local.pdf"
"$audit_dir/benchmark_pdf" "$audit_dir/spread.pdf" 1 -988 -1976
"$audit_dir/benchmark_pdf" "$audit_dir/local.pdf" 1 -988 -1976
python3 -B scripts/audits/compare_type4_readers.py \
  --render "$audit_dir/render" --pair "$audit_dir" --out "$audit_dir/readers"
```

## Why Coincident Shared Edges Can Leak Background

When two opaque regions each cover half a pixel and are independently antialiased to 0.5 coverage before source-over compositing, the result is $0.5 + (1 - 0.5) \times 0.5 = 0.75$, leaking 25% background ("conflation artifacts"; see [Li et al., Fig. 8](https://cseweb.ucsd.edu/~tzli/diffvg/diffvg.pdf#page=8), [Vello #49](https://github.com/linebender/vello/issues/49), [Vello #270](https://github.com/linebender/vello/issues/270), [Zhou et al. 2021](https://cseweb.ucsd.edu/~ravir/lifan_vectorizer.pdf#page=6), [Eisemann et al. 2009](https://graphics.tudelft.nl/~eisemann/publications/Eisemann2009VectorVisibility/vector_rendering_author_version.pdf#page=1), and [GL2PS](https://www.geuz.org/gl2ps/)).

MathDraw isolates layering bugs from shading-support bugs by replacing group interiors with flat solid fills under the exact same outer clip and group alpha. Continuous surfaces batch together; internal occlusion seams, hole rims, and sharp color jumps (e.g. cone base vs. wall) determine explicit clip boundaries. See [PDF 32000-1 Shading Dictionaries](https://opensource.adobe.com/dc-acrobat-sdk-docs/standards/pdfstandards/pdf/PDF32000_2008.pdf#page=190).

## Separating Outline Errors from Shading Gaps

1. Render the silhouette fill and raw shading separately at the same coordinates and scale (e.g. Core `Type4ClipStressDemo` Panel 4 at 8 px/pt, crop `(284, 245)` size `145 × 110 pt`).
2. Verify T-junction subdivision: a backing triangle spanning one long edge next to two short edges can miss interior pixels until split at the shared vertex. Regression: [gouraud_outline.rs](../../crates/mathdraw-core/tests/gouraud_outline.rs).
3. Subdivide long edges at neighboring short-edge endpoints before integer-grid polygon union so quantized endpoints match identically (cutting sphere-eversion ring counts from 17,382 to ~4,900).
4. Separate visible silhouette simplification (bounded chord error protecting holes and corners; cf. [CGAL 2D Polyline Simplification](https://doc.cgal.org/6.2/Polyline_simplification_2/index.html) and [GEOS CoverageSimplifier](https://libgeos.org/doxygen/classgeos_1_1coverage_1_1CoverageSimplifier.html)) from backing-color union.

## Why White Pinholes Appear at Low Zoom and Vanish When Zoomed In

When an angled edge clips a corner of a pixel, the viewer may sample the gradient outside the true triangle boundary (1 pt away at 0.5 px/pt, 4 pt away at 0.125 px/pt). [`shading_domain.rs`](../../crates/mathdraw-core/src/visibility/shading_domain.rs) builds a constrained triangulation covering the panel for each color region, splitting steep or multi-edge contacts along interior angle bisectors and emitting backing triangles before true facets inside the same stream. Clip paths enforce exact outlines, holes, and color seams without turning backing triangles into occluders or extra translucent layers.

[`check_type4.py`](../../scripts/audits/check_type4.py) verifies rendered pages directly:
- `check_triptych_coverage`: recolors all vertices/fills black and compares MuPDF renders across `0.125–4 px/pt` against a single solid black silhouette fill (must match pixel-for-pixel).
- `check_triptych_colours`: compares `0.5–3 px/pt` renders against 4× supersampled references, flagging any non-background interior pixel brightened by > 50 levels in R, G, and B simultaneously.

## File Size Breakdown

Compressed stream sizes on `21-six-hundred-cell` (bytes):

| `21-six-hundred-cell` | Paths & Other Streams | Type 4 Streams | Total PDF | Max Calls / Stream | Expanded Vertex Bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Before smoothing | 27,785 | 714,005 | 742,711 | 1 | 1,500,330 |
| Full shading domain `1fb2e76` | 342,335 | 680,274 | 1,040,746 | 1 | 1,297,480 |
| Visible-bounds batching | 346,229 | 400,600 | 782,750 | 1 | 810,400 |

Compared to `1fb2e76`, total PDF size drops by 257,996 bytes (+40,039 bytes / +5.39% vs. pre-smoothing), with every stream scanned once. Object streams cannot wrap shading streams, and linearization mainly affects streaming ([qpdf object streams](https://qpdf.readthedocs.io/en/stable/object-streams.html#object-streams), [linearization](https://qpdf.readthedocs.io/en/stable/linearization.html)).

## Reproducing Verification

Run from the repository root:

```sh
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
cargo test --locked -p mathdraw-core a_partial_translucent_fold
cargo test --locked -p mathdraw-core --test gouraud_outline
cargo test --locked -p mathdraw-export --test pdf_shading_b
cargo test --locked -p mathdraw-export --test export_regression
python3 -B scripts/audits/check_type4.py
python3 -B scripts/audits/check_stage_b.py
cc -std=c11 -O2 scripts/audits/benchmark_pdf.c -lmupdf -o target/benchmark_pdf
target/benchmark_pdf review/animations/sample/sphere-eversion/sphere_eversion_sample_s35.pdf 1 -988 -1976 -988
target/benchmark_pdf review/mathdraw_demos.pdf 0 -988
```

| Demo | Review Output | Focus |
| --- | --- | --- |
| [CylinderGeodesicsDemo](../../examples/plain/stress/CylinderGeodesicsDemo.hs) | `review/stress/full/18-cylinder-geodesics.pdf` | Shallow pipes, vertical joints, specular highlights, top sphere |
| [ChmutovSurfaceDemo](../../examples/plain/haskell/ChmutovSurfaceDemo.hs) | `review/chmutov_surface_demo.pdf` | Center hole rims, right panel upper/side rims |
| [Plain Type4ClipStressDemo](../../examples/plain/haskell/Type4ClipStressDemo.hs) | `review/type4_clip_stress_demo.pdf` | Circular silhouettes, cone base and neighbor contacts |
| [Core Type4ClipStressDemo](../../examples/core/haskell/Type4ClipStressDemo.hs) | `review/visibility/type4/core_type4_clip_stress_demo.pdf` | Panel 4 cone base vs. side-wall color jump |
| [BlenderUvSphereDemo](../../examples/plain/haskell/BlenderUvSphereDemo.hs) | `review/blender_uv_sphere.pdf` | UV lines and lattice sphere outlines |
| [HalvorsenAttractorDemo](../../examples/plain/stress/HalvorsenAttractorDemo.hs) | `review/stress/full/23-halvorsen-attractor.pdf` | Crossing occlusion, front/back wall color, local pinholes |

Reference baselines (`*-before.pdf` and `stress-accepted.pdf`) live in [`assets/type4/`](../../assets/type4/); historical annotations and raw timings are preserved in commit `14e59df`. Latest numbers: [Architecture Performance Baseline](ARCHITECTURE.md#performance-baseline).
