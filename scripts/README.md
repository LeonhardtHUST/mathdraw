# MathDraw Scripts Guide

The `scripts/` directory follows a **single-responsibility** layout: top-level files are directly executable CLI entry points (each handling one task, with `assemble_review.py` acting as the compendium facade), while shared libraries, specialized audits, and tests live in subdirectories.

Run all commands from the **repository root** (use `python3 -B` to avoid generating `__pycache__`).

## Top-Level Entry Points

| Script | Responsibility | Outputs / Effect |
| :--- | :--- | :--- |
| `render_demos.py` | Build and render Haskell (`Plain` / `Core`) and Rust static demos under `examples/` | `review/*.{pdf,svg,glb}` |
| `render_animations.py` | Build and render standalone MDVA vector animations | `review/animations/<sample\|full>/<name>/` |
| `render_showcase.py` | Assemble the three pure-vector SMIL SVG homepage animations | `assets/animations/*.svg` |
| `render_lab.py` | Compile and render `lab/demos/` figures | `review/lab/*.{pdf,svg}` (optionally text studies to `review/text/`) |
| `render_stress.py` | Render stress figures and offline videos (PDF / SVG / MP4) | `review/stress/<smoke\|full>/` |
| `assemble_review.py` | **Compendium facade**: dispatch generators as needed and assemble bookmarked PDF | `review/mathdraw_demos.pdf` and `.index.tsv` |
| `verify_all.py` | Full repository verification (hygiene, Rust tests, Haskell live daemon tests, assembly tests) | Terminal summary |
| `check_hygiene.py` | Code hygiene checks (function length, nesting depth, ASCII comments, tolerance sync, RPC version parity) | Terminal verification report |
| `package_release.py` | Inspect ELF requirements and stage-install before building the runtime, Core/Plain and Lab/Picture archives | `target/dist/mathdraw-*.tar.gz`, `SHA256SUMS` |

## Common Commands

### 1. Static Demos (`examples/`)

```sh
python3 -B scripts/render_demos.py
python3 -B scripts/render_demos.py --skip-rust-build --filter decal-visibility --verify-outputs
python3 -B scripts/render_demos.py --skip-rust
python3 -B scripts/render_demos.py --skip-haskell
```

### 2. Lab Demos (`lab/demos/`)

```sh
python3 -B scripts/render_lab.py
python3 -B scripts/render_lab.py --with-text-studies
python3 -B scripts/render_lab.py --skip-rust-build --filter quick_plot
```

### 3. Standalone MDVA Animations

```sh
python3 -B scripts/render_animations.py
python3 -B scripts/render_animations.py --profile full --filter sphere-eversion
python3 -B scripts/render_animations.py --verify-player
```

The 20-frame `box-transform` animation shares the same scene as Lab 29f. Assemble 29a–29f via `python3 -B scripts/assemble_review.py --only lab --filter box_transform --strict -o review/transform_box_six.pdf`, and verify PDF/SVG/offline player parity with `scripts/audits/check_transform_ink.py`. For the 20-frame mug-to-torus sample, both MDVA and standalone HTML sizes are compared against 1.8× the paired Rust output plus 11 KiB margin.

### 4. Homepage SMIL SVG Animations

```sh
python3 -B scripts/render_showcase.py
python3 -B scripts/render_showcase.py --skip-rust-build --filter sphere-eversion
```

### 5. Stress Figures & Offline Video

```sh
python3 -B scripts/render_stress.py
python3 -B scripts/render_stress.py --full
python3 -B scripts/render_stress.py --figure 10 --format svg
python3 -B scripts/render_stress.py --figure 13 --format mp4 --timeout 900
python3 -B scripts/render_stress.py --figure 14 --format pdf
python3 -B scripts/render_stress.py --figure 14 --format svg
python3 -B scripts/audits/check_stroke_exports.py
```

### 6. Bookmarked Review Compendium

```sh
python3 -B scripts/assemble_review.py --run --strict
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
python3 -B scripts/assemble_review.py --run --full --animations full
python3 -B scripts/assemble_review.py --run --only lab
python3 -B scripts/assemble_review.py --only lab --only text --original-width -o review/type.pdf
python3 -B scripts/assemble_review.py -o review/my-review.pdf --width 720
```

| Group (`--only`) | Bookmark Title | Source PDF Directory |
| :--- | :--- | :--- |
| `demo` | Plain & Core | `review/*.pdf` (Haskell static demos) |
| `rust` | Rust | `review/*.pdf` (Rust static demos) |
| `stress` | Stress | `review/stress/<smoke\|full>/` |
| `lab` | Lab | `review/lab/*.pdf` |
| `text` | Text & Formula | `review/text/*.pdf`, `review/text/after/`, `review/text/positioned/` |
| `stroke` | Stroke | `review/stroke/{opacity,assets,frames}.pdf` |
| `animation` | Animation keyframes | `review/animations/<sample\|full>/<name>/*.pdf` |

### 7. Repository Verification & Release Packaging

```sh
python3 -B scripts/verify_all.py
python3 -B scripts/verify_all.py --only hygiene --only review
python3 -B scripts/check_hygiene.py
python3 -B scripts/package_release.py
python3 -B scripts/tests/test_release.py                 # Full qualification; requires the optional toolchains
python3 -B scripts/tests/test_release.py --profile core  # Minimal Linux consumer; not full qualification
```

## Subdirectories

- `scripts/lib/`: Internal Python modules (`daemon.py`, `animations.py`, `review_sources.py`, `review_pdf.py`).
- `scripts/audits/`: Export audit and benchmark tools (`check_type4.py`, `check_stage_b.py`, `render_pdf_crop.c`, `type4_grouping_fixture.py` + `compare_type4_readers.py` — see [PDF Type 4](../docs/dev/PDF_TYPE4.md#controlled-clip-grouping-experiment), `benchmark_svg.py` — see [SVG](../docs/dev/SVG.md), `benchmark_pdf.c`, `check_text_exports.py`, `check_stroke_exports.py`, `check_animation.js`, `probe_pdf_shader.py`).
- `scripts/tests/`: Script and release tests (`test_review_svg.py`, `test_review_assembly.py`, `test_release.py`).
- `scripts/hygiene/`: Rust AST complexity and tolerance checkers invoked by `check_hygiene.py`.
- `scripts/text_audit/`, `scripts/stroke_audit/`: Text and stroke audit helpers (`text_audit/session.py` provides the shared RPC test client and `CORE_RPC_VERSION` constant).
