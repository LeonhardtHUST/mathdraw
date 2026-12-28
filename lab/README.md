# MathDraw Lab

Experimental high-level Haskell library and CLI built strictly on top of `MathDraw.Core` (zero `MathDraw.Plain` imports, zero modifications to upstream `crates/` or `haskell/`).

## Prerequisites

- GHC and the dependencies listed in [mathdraw-lab.cabal](mathdraw-lab.cabal) and [mathdraw.cabal](../haskell/mathdraw.cabal). Both `cabal` and GHC's bundled Cabal library use these manifests. When running without the `cabal` executable, make dependencies available to GHC via its package databases or `GHC_PACKAGE_PATH`. The CLI registers the two local libraries in `lab/.ghc-pkg-db/`.
- Built `mathdraw-daemon` binary (`target/release/mathdraw-daemon`, or `MATHDRAW_DAEMON` env var, or `mathdraw daemon` on `PATH`)
- Python 3.10+ (`pdfinfo` / `pdftoppm` for verification scripts)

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

`solveScene` checks the original residuals against `scTol`. A solution or a conjecture from sampled scenes carries numerical evidence only. `provePredicate` and `proveConjecture` use exact rational values of finite `Double` inputs and arbitrary-precision integer polynomial arithmetic. Rounding that took place before the call cannot be undone. Only `ProofProved` makes `isProved` true. Inspect `prSummary` for the conditions of a `ProofConditional` or the reason for a `ProofUnproved`. Both begin with `MathDraw Lab Prover can not prove it now.`

Geometric constructions and sampled fields return explicit errors for invalid inputs. Use `labResult` to propagate a failure in a figure. The default diffusion workspace budget is 256 MiB per grid. A sampled `Field3D` has a 128 MiB payload limit. See the [API reference](API_REFERENCE.md) for units, domain checks and worked examples.

## Evidence Index

- `lab/evidence/env.md` — toolchain & sandbox environment snapshot
- `lab/evidence/figures.tsv` — selected figures with commands, assertions and visual review notes
- `lab/evidence/recipe.md` — Experiment A (`withSplit` vs `RecipeAst` RPC counts)
- [Style composition and stroke output](evidence/style.md) — `StyleSpec` inheritance, joins, caps and miter limits
- `lab/evidence/watch.md` — `--watch` cold/hot compile & save-to-PDF benchmarks
- `lab/evidence/animation.md` — 300-frame single-session long run, out-of-order SHA & memory profiling
- `lab/evidence/api.tsv` — symbol-level usage & classification table
- [API reference](API_REFERENCE.md) — the `MathDraw.Lab` entry point, its 14 re-exports and the separate `Runner` and `Formula` modules
- `lab/evidence/decisions.md` — final Group 6 architectural decisions, 6 deletion experiments, and 3 `MathDraw.Plain` comparisons

## Publication Themes & Synthetic Euclidean Geometry

- **`MathDraw.Lab.Theme`**: Two-layer visual styling separating global figure grammar (`FigureTheme`: TikZ stroke ladder, palette, `TypoTeXMath` / `TypoSans`, arrow tips) from composable 2D coordinate shells (`PlotChrome` merged via `<>`). Ships three orthogonal presets: `themeTextbook` (open origin axes, `stealth` arrows, transparent tick numerals, direct LaTeX curve labels), `themeMonograph` (print-first monochrome ink + automatic dash hierarchy), and `themeScientific` (boxed frame, sans-serif, grid, legend).
- **`MathDraw.Lab.Euclid`**: Dedicated 2D synthetic Euclidean geometry DSL over `FigureTheme` (triangle centers, line/circle intersections, cubic Bezier circles/semicircles, `OverlayGroup` in/out circle clipping, right-angle & segment marks, directional LaTeX labels).
- **`MathDraw.Lab.GeometricScene`**: Pure-Haskell declarative 2D geometric constraint solver & automated conjecture finder inspired by Wolfram `GeometricScene` (forward-mode dual numbers, multi-start Levenberg-Marquardt, `RandomInstance`, `GeometricSolveValues`, `GeometricTest`, `FindGeometricConjectures`, `UnconstrainedParameters`, and `GeometricStep`).

```bash
lab/scripts/mathdraw-lab lab/demos/ThemeShowcase.hs -o lab/out/theme_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/EuclidShowcase.hs -o lab/out/euclid_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/AdvancedEuclid.hs -o lab/out/advanced_euclid.pdf
lab/scripts/mathdraw-lab lab/demos/GeometricSceneShowcase.hs -o lab/out/geometric_scene_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/AutoLabelShowcase.hs -o lab/out/auto_label_showcase.pdf
lab/scripts/mathdraw-lab lab/demos/CoaxialPencilsShowcase.hs -o lab/out/coaxial_pencils_showcase.pdf
```

## Text studies

[Typography and region layout](evidence/text-studies.md) covers the three typography examples and the glyph positioning proof. For file sizes and display times, see the [SVG measurements](../docs/SVG.md). [Formula backends](evidence/formula-backends.md) compares LaTeX, Typst and an optional live rtex session. The Lab uses public Core operations and its own Cabal project.
