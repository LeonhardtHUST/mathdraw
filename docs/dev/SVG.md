# SVG Size, First Paint, and Zoom Performance

MathDraw generates standalone SVG files directly. Surfaces, silhouettes, strokes, and glyphs remain vector geometry; raster inputs remain embedded images. Viewing requires no scripts, external fonts, or custom decoders.

## Why the Same Figure Is Larger in SVG Than PDF

PDF Type 4 shading streams share vertices across adjacent triangles, pack coordinates and colors in binary, and deflate the entire stream. Widely supported browser SVG has no equivalent mesh-gradient primitive ([SVG 2 Changes](https://www.w3.org/TR/SVG2/changes.html) deferred mesh gradients). MathDraw's SVG exporter fills each visible fragment with the mean RGB of its source triangle's three vertices, whereas PDF interpolates across the triangle interior. Compare silhouettes, occlusion, translucent layering, and shading separately.

The primary driver of SVG file size is writing too many primitives. The three Chmutov panels have many occluded folds after projection; emitting them forces viewers to parse XML nodes, resolve styles, and rasterize covered regions. Gzip reduces wire transfer size for XML, but decompression still pays the full DOM and paint cost.

## Design Trade-Offs from Open-Source Engines and Literature

| Reference | How MathDraw Uses It |
| --- | --- |
| [W3C SVG Minimization](https://www.w3.org/TR/SVG11/minimize.html), [SVG Path Syntax](https://www.w3.org/TR/SVG2/paths.html), [SVGO `convertPathData`](https://svgo.dev/docs/plugins/convertPathData/) | Quantize endpoints at native precision and emit integer relative deltas. Use `h`/`v` for axis-aligned segments, omit repeated command letters, and compute the next move after `z` from the closed subpath origin. |
| [SVGO `mergePaths`](https://svgo.dev/docs/plugins/mergePaths/), [Qt Quick Scenegraph Batching](https://doc.qt.io/qt-6/qtquick-visualcanvas-scenegraph-renderer.html) | Separate reorderability from style sharing. Because SVG lacks an export-side depth buffer, prove disjoint interiors within the existing paint order before batching by color. Overlapping translucent strokes composite individually. |
| [Matplotlib SVG Backend](https://github.com/matplotlib/matplotlib/blob/main/lib/matplotlib/backends/backend_svg.py), [SVGO `reusePaths`](https://svgo.dev/docs/plugins/reusePaths/), [SVG `<use>`](https://www.w3.org/TR/SVG2/struct.html#UseElement) | Reuse glyph outlines across font sizes for the same font instance. References cut path bytes, though each instance is still painted. Simulating Gouraud triangles with three linear gradients (as Matplotlib does) would explode gradient resources on million-triangle scenes. |
| [W3C Adjacent AA Discussion](https://lists.w3.org/Archives/Public/www-svg/2015Jun/0025.html), [`shape-rendering`](https://www.w3.org/TR/SVG2/painting.html#ShapeRenderingProperty), [Isolation](https://www.w3.org/TR/compositing-1/#isolation), [Clipping](https://www.w3.org/TR/css-masking-1/#clipping-paths) | Two independently antialiased halves covering 0.5 px each composite to 0.75, leaking 0.25 background. Multi-color surfaces emit a local pixel-center backing before reusing geometry for AA, with an outer clip bounding the group. `crispEdges` is only a hint and must be measured per viewer. |
| Battiato, Greco, Nicotra, [Compressed SVG Representation of Raster Images Vectorized by DDT Triangulation](https://diglib.eg.org/server/api/core/bitstreams/0d03d27c-a970-4414-a99e-0f397f7aaacc/content) | Eliminate shared geometry between adjacent triangles. MathDraw cancels opposite shared edges of equal-color facets directly, emitting standard paths and holes without script decoding. |
| Battiato, Puglisi, [Rendering Order Optimization for SVGStat Improvement](https://diglib.eg.org/items/68410019-b4bd-4858-9c1c-5193f9818b23) | Paint order affects boundary complexity. MathDraw preserves exact depth ordering and source facet colors, omitting a facet only when fully occluded. |
| Horak et al., [Comparing Rendering Performance of Common Web Technologies for Large Graphs](https://imld.de/cnt/uploads/Horak-2018-Graph-Performance.pdf), [On the Compression of SVG Images](https://sander.ginn.it/assets/files/master.pdf) | Measure byte size, interactive latency, and rendered output separately, including local pure-black interior checks so full-page similarity metrics do not mask hairline seams. |

An independent baseline test with [Scour](https://github.com/scour-project/scour) 0.38.2 (`--set-precision=8 --no-line-breaks --strip-xml-prolog`) on commit `14e59df` outputs (bytes):

| Sample | Original SVG | Scour |
| --- | ---: | ---: |
| Chmutov | 8,605,715 | 8,461,107 |
| Blender UV Sphere | 4,395,774 | 4,329,705 |
| Sphere Eversion `s35` | 7,687,135 | 7,432,950 |
| Type 4 Clip Stress | 1,188,872 | 1,004,840 |
| Lab Transform Comparison | 3,588,722 | 2,059,536 |
| Region Typesetting | 770,113 | 348,253 |

Scour helps text and regular paths but saves only 1.5%–3.3% on dense meshes. MathDraw therefore performs structural compression inside the exporter where paint order, font instances, and stroke metadata are still known.

## Implementation

1. **[Shared Coverage Computation](../../crates/mathdraw-core/src/scene/order.rs)**: Queries potential occluders front-to-back; facets jointly covered by multiple foreground facets are omitted. Partially visible facets keep their exact geometry and source color. Back-to-front ordering is preserved where depth conflicts exist; non-overlapping peers group by first-seen color.
2. **[Facet Export](../../crates/mathdraw-export/src/svg/mesh.rs)**: Unifies opaque facet winding, cancels opposite shared edges, and closes remaining boundaries with nonzero winding to preserve holes. Removes only strictly collinear interior vertices. Multi-color surfaces compute a single group clip from shared boundaries; sheet/object opacity is applied once at the group level.
3. **[Path Encoding](../../crates/mathdraw-export/src/svg/path.rs)**: Preserves 0.01 pt mesh precision and 0.0001 pt detail precision, factoring common decimal powers into integer coordinates plus uniform scaling. Same-layer, same-color translucent facets with disjoint interiors share a path while overlapping regions layer separately to preserve transmittance. Identical strokes inherit group attributes (splitting when dash phase changes); hairline `vector-effect` stays per element.
4. **[Overlays & Text](../../crates/mathdraw-export/src/svg/overlay.rs)**: Reuses the same facet exporter. Adjacent equal-color rectangles whose union is a rectangle cancel their shared edge. Glyphs register by `(font digest, face index, variation axes, glyph ID)` in native design units; `<use>` instances carry position, size, color, and transform.
5. **[SMIL Assembly](../../scripts/lib/showcase_svg.py)**: Prefixes per-frame IDs and references while preserving viewBox and paths. The dodecahedron unfolding demo writes its SMIL timeline directly.

### Output Precision

`shipoutSvg path defaultSvgSpec box` keeps 0.01 pt mesh precision, 0.0001 pt detail precision, and RGB8 colors. Mean facet color is evaluated once on the source triangle and reused across occluded fragments.

For compact animations, `MathDraw.Plain`'s `animationSvgSpec` sets a 0.075 pt mesh coordinate bound and 2 RGB8 levels per channel. Shared vertices quantize consistently while guarding against winding flips or degenerate triangles. See [precision.rs](../../crates/mathdraw-export/src/svg/precision.rs) and [Core Primitives](../manual/en/PRIMITIVES.md).

## Measurements & Benchmarks

### Single-Page Corpus

Fixed 116-file corpus comparing opaque-coverage optimization against baseline `14e59df` (same machine, scenes, and settings; sizes in bytes). Full manifest in [svg_sizes.tsv](../../scripts/audits/svg_sizes.tsv):

| Subset | Files | Baseline SVG | Current SVG | Paired PDF | SVG Reduction | Current SVG / PDF |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| All | 116 | 250,302,126 | 64,521,732 | 34,551,149 | 74.22% | 1.87 |
| Full-size stress | 46 | 175,835,912 | 31,575,855 | 21,070,939 | 82.04% | 1.50 |
| Animation keyframes | 10 | 25,048,053 | 15,010,869 | 6,714,114 | 40.07% | 2.24 |
| Lab | 27 | 15,584,981 | 5,867,578 | 2,317,282 | 62.35% | 2.53 |

113 of 116 SVGs shrank (the 3 raster-wrapped samples stayed unchanged). Total SVG/PDF ratio fell from 7.24 to 1.87; `<path>` elements dropped from 2,717,743 to 793,037; `<use>` rose from 19 to 7,229; `<image>` stayed at 12. Per-file gzip total dropped from 45,767,049 to 18,321,157 bytes. Paired PDFs are byte-identical. Translucent sphere-eversion keyframes still paint facets individually (`s0` and `s7` are 7.15× and 7.12× their paired PDF).

### Native Rasterization (`librsvg`)

Intel Core i3-10110U, `librsvg 2.63.5` + `Cairo 1.18.6` from memory; medians of 3 runs in ms (`baseline → current`):

| File | SVG Bytes | Parse | First Paint (incl. parse) | Redraw |
| --- | ---: | ---: | ---: | ---: |
| `blender_uv_sphere` | 4,395,774 → 349,660 | 211 → 7 | 927 → 97 | 724 → 115 |
| `chmutov_surface_demo` | 8,605,715 → 1,858,492 | 768 → 108 | 2,324 → 674 | 1,530 → 637 |
| `18-cylinder-geodesics` | 4,377,889 → 1,669,172 | 275 → 78 | 678 → 342 | 332 → 235 |
| `20-gyroid-heat-exchanger` | 26,183,150 → 1,831,149 | 3,408 → 44 | 8,167 → 550 | 4,934 → 661 |
| `21-six-hundred-cell` | 2,359,526 → 785,089 | 132 → 30 | 698 → 362 | 703 → 518 |
| `23-halvorsen-attractor` | 5,927,156 → 1,716,924 | 396 → 70 | 1,415 → 538 | 1,135 → 557 |
| `type4_clip_stress_demo` | 1,188,872 → 351,209 | 38 → 11 | 195 → 109 | 178 → 138 |

Summed medians across the 7 files dropped from 14,404 ms to 2,672 ms (first paint) and from 9,535 ms to 2,862 ms (redraw).

### Browser (`Chrome`)

Headless Chrome 159.0.8154.112 (isolated profile, GPU/network cache disabled, alternating baseline/current across 3 runs, median ms; first screenshot at 1 px/pt, zoomed screenshot at 2 px/pt):

| File | `load` Event | First Screenshot | Zoomed Screenshot |
| --- | ---: | ---: | ---: |
| `sphere_eversion_sample_s2` | 2,045 → 1,406 | 2,609 → 1,867 | 597 → 527 |
| `sphere_eversion_sample_s35` | 1,315 → 862 | 1,700 → 1,327 | 440 → 469 |
| `blender_uv_sphere` | 593 → 28 | 991 → 120 | 197 → 150 |
| `chmutov_surface_demo` | 1,586 → 331 | 2,137 → 667 | 296 → 203 |
| `core_section_intersection_demo` | 111 → 67 | 257 → 148 | 135 → 135 |
| `core_surface_split_demo` | 89 → 61 | 216 → 144 | 165 → 128 |
| `11_gradient_contours` | 28 → 24 | 71 → 76 | 60 → 76 |
| `09-gouraud-300-2048` | 763 → 89 | 1,135 → 295 | 465 → 289 |
| `18-cylinder-geodesics` | 668 → 212 | 885 → 424 | 135 → 148 |
| `19-borromean-seifert` | 809 → 221 | 1,229 → 618 | 413 → 385 |
| `20-gyroid-heat-exchanger` | 5,556 → 140 | 7,567 → 599 | 1,634 → 758 |
| `21-six-hundred-cell` | 348 → 109 | 708 → 622 | 418 → 784 |
| `23-halvorsen-attractor` | 1,041 → 343 | 1,490 → 899 | 455 → 612 |
| `RegionTypesettingDemo` | 30 → 22 | 98 → 69 | 80 → 84 |
| `type4_clip_stress_demo` | 91 → 47 | 206 → 127 | 126 → 151 |

All 15 pages fired `load` faster (total 15,073 → 3,962 ms), 14 finished first screenshot faster (21,299 → 8,002 ms), and zoomed screenshots totaled 5,616 → 4,899 ms (7 faster, 1 tied, 7 slower — notably `21-six-hundred-cell` +366 ms and `23-halvorsen-attractor` +157 ms due to clip-group double-painting).

### Frames and Animations

- All 116 pairs were rendered at 1 px/pt in both `librsvg` and `resvg`; all 15 Chrome samples parsed cleanly. 14 PDFs were rendered at 6 px/pt in MuPDF and Lanczos-downsampled to 1 px/pt as silhouette/color references.
- On Mandelbrot `09-gouraud` (300/500/800 densities at 0.5/1/3 px/pt), the 300-density low-res check eliminated all 144 background-leak pixels (all 9 combinations now pure black, fully opaque); full-page mean absolute RGB channel difference vs. PDF dropped from 12.51 / 7.35 to 1.33 / 1.44 (0–255 scale) on 500 / 800.
- [Automated regressions](../../crates/mathdraw-export/tests/svg_output.rs) cover occlusion, winding, holes, source color, translucent groups, overlap counts, strokes, coordinates, glyphs, and visibility budgets.

#### Sphere Eversion

Baseline vs. source-facet mean color + same-layer translucent merging (6 static keyframes at default precision; 21-frame SMIL with `animationSvgSpec`; `librsvg` from memory, median of 3 runs):

| Output | Bytes | Paths | First Paint (ms) | Redraw (ms) |
| --- | ---: | ---: | ---: | ---: |
| 6 static frames total | 14,977,385 → 6,352,651 | — | — | — |
| `s35` alone | 4,243,637 → 1,859,112 | 101,822 → 15,091 | 1,001.61 → 279.92 | 521.09 → 251.37 |
| [21-frame SMIL](../../assets/animations/sphere-eversion.svg) | 4,613,034 → 2,078,946 | 91,347 → 18,432 | 433.69 → 101.27 | 13.11 → 8.20 |

Compared to the v0.1.0 homepage animation (2,176,301 bytes), the 21-frame SMIL is 4.47% smaller with 0.592 mean RGB channel difference (0–255) at 1 px/pt. [Assembly tests](../../scripts/tests/test_review_svg.py) verify local references, frame IDs, and SMIL timing.

## Reproducing Benchmarks

Generate the `review/` corpus via [scripts/README.md](../../scripts/README.md), then run [benchmark_svg.py](../../scripts/audits/benchmark_svg.py):

```sh
python3 -B scripts/audits/benchmark_svg.py --manifest scripts/audits/svg_sizes.tsv --check-grid >target/svg-sizes.tsv
python3 -B scripts/audits/benchmark_svg.py --baseline "$BASELINE" --filter 'chmutov_surface|blender_uv|type4_clip|18-cylinder|20-gyroid|21-six-hundred|23-halvorsen' --repeat 3 >target/svg-times.tsv
```

Size/node/reference checks need only the Python standard library; pixel and timing checks also require PyGObject, pycairo, and `librsvg`. `parse_ms` measures in-memory DOM parsing, `first_ms` includes parsing plus 1 px/pt first paint, and `redraw_ms` repaints the parsed document at 2 px/pt.
