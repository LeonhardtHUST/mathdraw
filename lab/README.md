# MathDraw Lab

Experimental high-level Haskell library and CLI built strictly on top of `MathDraw.Core` (zero `MathDraw.Plain` imports, zero modifications to upstream `crates/` or `haskell/`).

## Prerequisites

- GHC and the dependencies listed in [mathdraw-lab.cabal](mathdraw-lab.cabal) and [mathdraw.cabal](../haskell/mathdraw.cabal). Both `cabal` and GHC's bundled Cabal library use these manifests. When running without the `cabal` executable, make dependencies available to GHC via its package databases or `GHC_PACKAGE_PATH`. The CLI registers the two local libraries in `lab/.ghc-pkg-db/`.
- Built `mathdraw-daemon` binary (`target/release/mathdraw-daemon`, or `MATHDRAW_DAEMON` env var, or `mathdraw daemon` on `PATH`)
- Python 3.10+; Lab PDF publication requires `qpdf` 11+ on PATH. SVG-only publication uses Python’s standard XML parser. The verification suite also uses `pdfinfo`. The text checks use `fc-match` with Noto Naskh Arabic, Noto Sans Hebrew and Noto Sans CJK SC. The full pixel checks use Pillow, `pdftoppm` and `rsvg-convert`. The formula example uses LaTeX and `dvisvgm`.

## Quickstart

### 1. Render Your First Figure (Script Mode)

Run any script or module defining `figure :: Figure` (defaults to `<stem>.pdf` if `-o` is omitted):

```bash
lab/scripts/mathdraw-lab lab/demos/MultiPanelGaussian.hs -o lab/out/gauss.pdf
```

Use `--both` for PDF and SVG, or `--preview` to open the output after a successful render. Extensions are case insensitive. The CLI checks each staged file and destination before replacing any output. If the second replacement fails it restores the previous files. If restoration itself fails the diagnostic identifies the retained backup directory. Each rename is atomic. Readers can briefly see different generations of the two files, and a power failure can interrupt publication.

### 2. Render Another Target from the Same File

Use `--target <identifier>` to select any top-level `Figure` binding (restricted to safe simple identifiers):

```bash
lab/scripts/mathdraw-lab lab/demos/QuickPlot2D.hs --target envelope -o lab/out/env.svg
lab/scripts/mathdraw-lab lab/demos/StyleReplications.hs --target gauss01Paper -o lab/out/gauss_paper.pdf
```

The CLI stages outputs before replacing the current version. It parses SVG to the end of the document and checks the SVG namespace. For generated PDFs, it requires a final end marker, a clean qpdf structural check, a positive page count consistent with the page tree, finite nonempty MediaBox/CropBox rectangles with a nonempty visible intersection (inheriting page-tree definitions and defaulting CropBox to MediaBox), and page content streams. A missing checker or a malformed file fails the attempt without firing the render hook. With `--both`, both candidates must pass before either is renamed. These are structural checks, not checks of figure meaning, font coverage or visual fidelity.

Pass `--receipt` to append one JSON line (`event: "mathdraw.lab.published"`) to ordinary CLI output **after** successful replacement. It records the selected target, SHA-256 of each staged artifact, and the tracked source hashes checked immediately before publication. Single-shot checks only the entry source; watch checks the local Haskell files discovered by its dependency scan. External data, fonts, tools and build caches are not attested. Failure/staleness emits no success receipt; an older file remaining on disk is not evidence for the new attempt.

### 3. Edit Local Helper Modules & Live Refresh (`--watch`)

`mathdraw-lab` adds the source file's directory to GHC's search path. The watcher reads the local import graph from `ghc -M`, including nested modules, and keeps the last known dependencies during a compile error. Files changed while rendering trigger a fresh build before publication.

```bash
lab/scripts/mathdraw-lab lab/demos/HelixSection3D.hs --watch -o lab/out/helix.pdf
```

Useful watch options:
- `--poll-ms 120` / `--debounce-ms 120` — polling & coalescing intervals
- `--opt-level 0|1` — GHC optimization level (`-O0` for fast 2D edit loops; `-O1` for dense 3D scenes)
- `--on-render /path/to/hook` — invoked once per successful publish without shell expansion
- `ghcid` remains supported as an external watcher driving single-shot `mathdraw-lab`.

## Declarative 2D & 3D Pictures (`MathDraw.Lab.Picture`)

For beginner-friendly, TikZ-style figures with zero `LANGUAGE` pragmas, import `MathDraw.Lab.Picture` directly (it is intentionally not re-exported from `MathDraw.Lab` to keep short names like `fill`, `stroke`, `sphere`, and `plot` collision-free). It provides three entrypoints—`picture3d`, `picture2d`, and the axis-free `canvas2d`—with compile-time option scoping and `Core.transformBox` style presets (`penAndWash`, `engraving`, `sketchOnly`, `compactIso`, `handDrawn`).

```sh
python3 -B lab/scripts/mathdraw-lab lab/demos/PictureShowcase.hs -o lab/out/picture_showcase.pdf
python3 -B lab/scripts/mathdraw-lab lab/demos/Picture2DReplica.hs -o lab/out/picture2d_replica.pdf
python3 -B lab/scripts/mathdraw-lab lab/demos/PictureCanvasDemo.hs -o lab/out/napoleon_canvas.pdf
```

See [Section 19 of API_REFERENCE.md](API_REFERENCE.md) for the complete symbol table and runnable examples.

## Hatching regions and sketching text

[SketchShowcase](demos/SketchShowcase.hs) puts the four Boolean operations beside a multilingual lettering sheet. The final row shows the same Gaussian integral as a LaTeX original and a hand-drawn vector outline.

```sh
python3 -B lab/scripts/mathdraw-lab lab/demos/SketchShowcase.hs -o review/lab/28_sketch_showcase.pdf --both
```

`sketchRegion` clips the full hatch strokes, including the tip of each pen. An optional outline is drawn separately. `sketchText` returns the original shaping metrics alongside the drawing. Select `JoinedRun` for connected lettering, or `PerGlyph` for independent glyph positions and angles. `sketchFormula` applies one deformation to all parts of a formula. See the [API and examples](API_REFERENCE.md#regions-and-text).

## Drawing on a projected scene

[BoxTransformShowcase](demos/BoxTransformShowcase.hs) applies Core selections and the pure [Sketch](src/MathDraw/Lab/Sketch.hs) brushes `sketchPen` and `hatchShadow` to an ordered box. The six pages cover line extraction, path fitting, selective strokes over shading, sketch order, hatching with holes and a moving view. [BoxTransformAnimation](demos/BoxTransformAnimation.hs) uses the same frame function.

```sh
python3 -B scripts/render_lab.py --filter BoxTransformShowcase
python3 -B scripts/assemble_review.py --only lab --filter box_transform --strict -o review/transform_box_six.pdf
python3 -B scripts/render_animations.py --profile sample --filter box-transform --verify-player
```

## Verification Suite

Run from the repository root:

```bash
python3 lab/scripts/check_lab.py --smoke   # Fast hygiene + LabSpec + 01/04 + error preservation
python3 lab/scripts/check_lab.py --all     # All registered figures, API, LabSpec, CLI and watch checks
python3 scripts/render_lab.py --skip-rust-build  # Refresh PDF and SVG in review/lab
python3 lab/scripts/check_lab.py --bench   # Compile, shared-split, watch, and 300-frame animation benchmarks
```

The [verification script](scripts/check_lab.py) checks each registered test name exactly once. Its `review_jobs()` list defines the figure set for both verification and rendering. Visual review remains a separate step.

## Numerical results and proofs

Use the same `Constraint` for a construction, a local premise in `assuming`, a numerical check with `geometricTest`, or a goal for `provePredicate`. Fixed values remain exact inputs to the numerical solver. The solver checks the residuals of the original relations against `scTol`. Samples supply candidate conjectures.

The prover lifts finite `Double` values to exact binary rationals and uses integer polynomial arithmetic. It checks signs and revisits the original equations where an elimination multiplier vanishes. Only `ProofProved` makes `isProved` true. Inspect `prAssumptions` for the explicit premises, `prNonDegeneracy` for unresolved conditions and `prSummary` for the verdict. A proof establishes an implication for all configurations satisfying the premises. The [API reference](API_REFERENCE.md#numerical-solving-conjectures-and-proofs) describes the supported relations and resource limits.

Euler and Simson each assume a noncollinear triangle. The Simson proof covers every point on the circumcircle. The [illustration](demos/GeometricSceneShowcase.hs) applies additional constraints only to select the displayed instance.

Geometric constructions and sampled fields return explicit errors for invalid inputs. Use `labResult` to propagate a failure in a figure. The default diffusion workspace budget is 256 MiB per grid. A sampled `Field3D` has a 128 MiB payload limit. See the [API reference](API_REFERENCE.md) for units, domain checks and worked examples.

## Evidence Index

- `lab/evidence/env.md` — toolchain & sandbox environment snapshot
- `lab/evidence/figures.tsv` — selected figures with commands, assertions and visual review notes
- `lab/evidence/recipe.md` — Experiment A (`withSplit` vs `RecipeAst` RPC counts)
- [Style composition and stroke output](evidence/style.md) — `StyleSpec` inheritance, joins, caps and miter limits
- `lab/evidence/watch.md` — `--watch` cold/hot compile & save-to-PDF benchmarks
- `lab/evidence/animation.md` — 300-frame single-session long run, out-of-order SHA & memory profiling
- `lab/evidence/api.tsv` — symbol-level usage & classification table
- [API reference](API_REFERENCE.md) — the `MathDraw.Lab` entry point, its 16 re-exports and the separate `Runner` and `Formula` modules
- `lab/evidence/decisions.md` — final Group 6 architectural decisions, 6 deletion experiments, and 3 `MathDraw.Plain` comparisons

## Publication Themes & Synthetic Euclidean Geometry

- **`MathDraw.Lab.Theme`**: Two-layer visual styling separating global figure grammar (`FigureTheme`: TikZ stroke ladder, palette, `TypoTeXMath` / `TypoSans`, arrow tips) from composable 2D coordinate shells (`PlotChrome` merged via `<>`). Ships three orthogonal presets: `themeTextbook` (open origin axes, `stealth` arrows, transparent tick numerals, direct LaTeX curve labels), `themeMonograph` (print-first monochrome ink + automatic dash hierarchy), and `themeScientific` (boxed frame, sans-serif, grid, legend).
- **`MathDraw.Lab.Euclid`**: Dedicated 2D synthetic Euclidean geometry DSL over `FigureTheme` (triangle centers, line/circle intersections, cubic Bezier circles/semicircles, `OverlayGroup` in/out circle clipping, right-angle & segment marks, directional LaTeX labels).
- **`MathDraw.Lab.GeometricScene`** combines geometric construction, local assumptions, numerical solving, conjecture discovery and exact algebraic proofs. See [Numerical results and proofs](#numerical-results-and-proofs).

```bash
lab/scripts/mathdraw-lab lab/demos/ThemeShowcase.hs -o lab/out/theme_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/EuclidShowcase.hs -o lab/out/euclid_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/AdvancedEuclid.hs -o lab/out/advanced_euclid.pdf
lab/scripts/mathdraw-lab lab/demos/GeometricSceneShowcase.hs -o lab/out/geometric_scene_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/AutoLabelShowcase.hs -o lab/out/auto_label_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/CoaxialPencilsShowcase.hs -o lab/out/coaxial_pencils_showcase.pdf
```

## Text studies

[Typography and region layout](evidence/text-studies.md) covers the three typography examples and the glyph positioning proof. For file sizes and display times, see the [SVG measurements](../docs/dev/SVG.md). [Formula backends](evidence/formula-backends.md) compares LaTeX, Typst and an optional live rtex session. The Lab uses public Core operations and its own Cabal project.
