# MathDraw

MathDraw is a programmable vector graphics engine for 2D and 3D creation, powered by a Rust geometry and visibility kernel and a Haskell frontend.

From precise mathematical illustrations and scientific visualization to expressive hand-drawn graphics, procedural geometry, and animation, MathDraw offers multiple levels of abstraction without prescribing a particular way to create.

Its native vector pipeline produces publication-quality PDF and SVG, alongside interactive GLB models, compact vector animations (MDVA and HTML), and offline video exports.

[Quickstart](docs/manual/en/QUICKSTART.md) ([中文](docs/manual/zh-CN/QUICKSTART.md)) · [Cookbook](docs/manual/en/COOKBOOK.md) ([中文](docs/manual/zh-CN/COOKBOOK.md)) · [Primitives](docs/manual/en/PRIMITIVES.md) ([中文](docs/manual/zh-CN/PRIMITIVES.md)) · [Plain Format](docs/manual/en/PLAIN.md) ([中文](docs/manual/zh-CN/PLAIN.md)) · [Symbols](docs/manual/en/SYMBOLS.md) ([中文](docs/manual/zh-CN/SYMBOLS.md)) · [Lab API](lab/API_REFERENCE.md) · [Architecture](docs/dev/ARCHITECTURE.md) · [CAS Adapter](docs/dev/CAS_ADAPTER.md) · [Roadmap](docs/dev/ROADMAP.md) · [License](LICENSE)


## The primitives are ours. The possibilities are yours.

```txt
I just wanted to plot z = xy.

Things escalated.
```

## Gallery

All 20 items below are generated directly by MathDraw: 15 static vector renders (PDF/SVG), 3 standalone pure-vector SMIL SVG animations (zero bitmaps, zero JavaScript), and 2 offline high-frame-rate MP4 exports from reusable prepared scenes.

<table>
  <tr>
    <td align="center" width="25%">
      <a href="assets/gallery/pantheon-cutaway.png"><img src="assets/gallery/pantheon-cutaway.png" width="210" alt="Pantheon 180-degree cutaway with exact 3D HLR"/></a><br/>
      <strong>Pantheon Cutaway</strong><br/>
      <sub>3D solid boolean cutaway · 28×5 coffered dome · exact HLR · <a href="examples/plain/stress/PantheonStage2Demo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/surface-plot-3d.png"><img src="assets/gallery/surface-plot-3d.png" width="210" alt="3D contour-banded surface plot with scientific axes"/></a><br/>
      <strong>3D Contour Surface</strong><br/>
      <sub>Smooth <code>makeBands</code> contours · 3D coordinate box · LaTeX labels · <a href="examples/plain/haskell/SurfacePlot3DDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/saddle-lattice-3d.png"><img src="assets/gallery/saddle-lattice-3d.png" width="210" alt="Hyperbolic paraboloid saddle with 3D cube lattice"/></a><br/>
      <strong>Saddle &amp; 3D Lattice</strong><br/>
      <sub>Hyperbolic paraboloid · 27-vertex lattice · 3D occlusion labels · <a href="lab/demos/SaddleLattice3D.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/particle-showcase.png"><img src="assets/gallery/particle-showcase.png" width="210" alt="3D particle system showcase"/></a><br/>
      <strong>Particle Systems</strong><br/>
      <sub>Lorenz attractor, helical vortex &amp; Gaussian cloud in <code>Lab</code> · <a href="lab/demos/ParticleShowcase.hs">source</a></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="25%">
      <a href="assets/gallery/bearing-exploded.png"><img src="assets/gallery/bearing-exploded.png" width="210" alt="ISO 608 deep groove ball bearing exploded assembly"/></a><br/>
      <strong>Exploded Ball Bearing</strong><br/>
      <sub>ISO 608 exploded CAD assembly · Gouraud metal · callouts &amp; BOM · <a href="examples/plain/haskell/BearingExplodedDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/bidi-text-extrude.jpg"><img src="assets/gallery/bidi-text-extrude.jpg" width="210" alt="Multilingual bidirectional 3D glyph outline extrusion"/></a><br/>
      <strong>Multilingual 3D Text</strong><br/>
      <sub>CJK / Latin / Arabic bidi shaping · <code>Region2</code> 3D relief extrusion · <a href="examples/plain/haskell/BidiTextExtrudeDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/mandelbulb-3d.jpg"><img src="assets/gallery/mandelbulb-3d.jpg" width="210" alt="Mandelbulb p=8 3D fractal implicit isosurface"/></a><br/>
      <strong>Mandelbulb 3D (p = 8)</strong><br/>
      <sub>160³ Surface Nets implicit isosurface · 189k tris · Type 4 PDF · <a href="examples/plain/haskell/MandelbulbDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/t4-phage.png"><img src="assets/gallery/t4-phage.png" width="210" alt="Bacteriophage T4 procedural molecular cutaway"/></a><br/>
      <strong>Bacteriophage T4</strong><br/>
      <sub>Procedural molecular model · capsid cutaway &amp; dsDNA · <a href="examples/plain/haskell/T4PhageDemo.hs">source</a></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="25%">
      <a href="assets/gallery/picture-showcase.png"><img src="assets/gallery/picture-showcase.png" width="210" alt="MathDraw.Lab.Picture style presets comparison"/></a><br/>
      <strong>Declarative <code>Picture</code></strong><br/>
      <sub>Native, <code>penAndWash</code>, <code>engraving</code> &amp; <code>sketchOnly</code> presets · <a href="lab/demos/PictureShowcase.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/sketch-showcase.png"><img src="assets/gallery/sketch-showcase.png" width="210" alt="Hand-drawn sketch, hatching and projected ink"/></a><br/>
      <strong>Sketch &amp; Hatching</strong><br/>
      <sub><code>sketchRegion</code>, joined cursive runs &amp; projected ink · <a href="lab/demos/SketchShowcase.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/pde-silk-veil.png"><img src="assets/gallery/pde-silk-veil.png" width="210" alt="PDE silk veil translucent vector surface"/></a><br/>
      <strong>PDE Silk Veil</strong><br/>
      <sub>Translucent Gouraud wave veil &amp; layered depth sorting · <a href="lab/demos/PdeSilkVeilDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/theme-showcase.png"><img src="assets/gallery/theme-showcase.png" width="210" alt="Publication-grade FigureTheme comparison"/></a><br/>
      <strong>Publication Themes</strong><br/>
      <sub><code>themeTextbook</code> / <code>themeMonograph</code> / <code>themeScientific</code> · <a href="lab/demos/ThemeShowcase.hs">source</a></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="25%">
      <a href="assets/gallery/coaxial-pencils.png"><img src="assets/gallery/coaxial-pencils.png" width="210" alt="Orthogonal coaxial circle pencils with 50 auto-placed labels"/></a><br/>
      <strong>Coaxial Circle Pencils</strong><br/>
      <sub><code>MathDraw.Lab.Euclid</code> · 50 collision-free labels via <code>euAutoLabels</code> · <a href="lab/demos/CoaxialPencilsShowcase.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/geometric-scene.png"><img src="assets/gallery/geometric-scene.png" width="210" alt="Declarative geometric constraint solver and Wu prover"/></a><br/>
      <strong>Solver &amp; Wu Prover</strong><br/>
      <sub>Malfatti, Steiner 6-circle chain, Varignon &amp; Simson proofs · <a href="lab/demos/GeometricSceneShowcase.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/gallery/cylinder-geodesics.webp"><img src="assets/gallery/cylinder-geodesics.webp" width="210" alt="Geodesics on a translucent cylinder connecting two points via a straight ruling and helical curves"/></a><br/>
      <strong>Cylinder Geodesics</strong><br/>
      <sub>Ruling &amp; helical geodesic family · translucent glass cylinder (PBR) · layered depth sorting · <a href="examples/plain/stress/CylinderGeodesicsDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/animations/sphere-eversion.svg"><img src="assets/animations/sphere-eversion.svg" width="210" alt="Pure-vector SMIL SVG animation of sphere eversion"/></a><br/>
      <strong>Sphere Eversion (SVG)</strong><br/>
      <sub>Bednorz–Bednorz analytic homotopy · pure SMIL vector · <a href="examples/plain/haskell/SphereEversionAnim.hs">source</a></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="25%">
      <a href="assets/animations/genus-morph.svg"><img src="assets/animations/genus-morph.svg" width="210" alt="Pure-vector SMIL SVG animation of genus topological morph"/></a><br/>
      <strong>Genus Morph (SVG)</strong><br/>
      <sub>Genus 0 → 1 → 2 → 0 SDF blend · <code>meshFromField3D</code> · <a href="examples/plain/haskell/GenusMorphAnim.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/animations/dodecahedron-unfolding.svg"><img src="assets/animations/dodecahedron-unfolding.svg" width="210" alt="Pure-vector SMIL SVG animation of dodecahedron unfolding"/></a><br/>
      <strong>Dodecahedron Net (SVG)</strong><br/>
      <sub>Hinged unfolding tree · <code>fitViewPreparedFrames</code> · 70 frames · <a href="examples/plain/stress/DodecaNetDemo.hs">source</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/animations/observatory-build.mp4"><img src="assets/animations/observatory-build.jpg" width="210" alt="Orbital observatory assembly animation"/></a><br/>
      <strong>Orbital Observatory (MP4)</strong><br/>
      <sub>31-node / 11-mesh prepared scene · 2,400 SVG frames · 120 fps / 20 s · <a href="assets/animations/observatory-build.mp4">video</a></sub>
    </td>
    <td align="center" width="25%">
      <a href="assets/animations/mandelbrot-zoom.mp4"><img src="assets/animations/mandelbrot-zoom.jpg" width="210" alt="Mandelbrot deep zoom animation"/></a><br/>
      <strong>Mandelbrot Zoom (MP4)</strong><br/>
      <sub>Per-frame math domain update · 300 frames · 30 fps / 10 s · <a href="assets/animations/mandelbrot-zoom.mp4">video</a> · <a href="examples/plain/stress/MandelbrotDemo.hs">source</a></sub>
    </td>
  </tr>
</table>

Rebuild the three SMIL SVG animations directly with `python3 -B scripts/render_showcase.py`.

**Beyond the gallery:** Explore the full [MathDraw Demos](https://github.com/zongpingding/mathdraw/releases) compendium (`mathdraw_demos.pdf`), distributed with each release.

## One Kernel, Many Ways to Create

MathDraw separates graphical mechanisms from the ways they are expressed. Its core provides composable primitives rather than prescribing a fixed drawing language or a particular workflow.

The four frontend levels offer different balances between control and convenience. They are independent entry points into the same graphical capabilities, not mandatory stages of a learning path.

Use the primitives directly, compose them functionally, build your own domain-specific libraries, or work with a declarative drawing language. No single frontend defines the limits of MathDraw.

## Four-Tier Frontend Architecture

MathDraw organizes its Haskell frontends by **decreasing authoring difficulty** (not a mandatory dependency chain — for example, `MathDraw.Lab` builds directly on `MathDraw.Core`, independently of `MathDraw.Plain`, and you can enter at any level):

| Level | Frontend | Role |
| --- | --- | --- |
| 1 | **`MathDraw.Core`** *(Core Primitive)* | Irreducible micro-kernel (`Draw` primitives, 2D box layout, Core RPC v14); zero defaults, maximum control. [Primitives](docs/manual/en/PRIMITIVES.md) |
| 2 | **`MathDraw.Plain`** | Functional composition (`\|>`, `default*`, `with*`), 3D algebra, analytic sampling, and general 2D/3D drawing. [Plain Manual](docs/manual/en/PLAIN.md) |
| 3 | **`MathDraw.Lab`** *(`Figure` + Libraries)* | Multi-panel figure layout, publication themes (`FigureTheme`), Euclidean & hyperbolic geometry, declarative constraint solver & Wu prover, and sketching. [Lab API](lab/API_REFERENCE.md) |
| 4 | **`MathDraw.Lab.Picture`** *(`Picture` + Libraries)* | TikZ-inspired, type-safe declarative EDSL (`picture3d`, `picture2d`, `canvas2d`) with compile-time option checking and one-line style presets. [Lab API](lab/API_REFERENCE.md) |

- **Zero pragmas in kernel**: `MathDraw.Core` and `MathDraw.Plain` are pure Haskell2010. User scripts written with `MathDraw.Lab.Picture` also require **zero `LANGUAGE` pragmas** (GHC type-level extensions are confined to the library internals).
- **`Figure` vs. `Picture`**: Use `Picture` for concise, declarative single-scene 3D/2D diagrams with scoped options and style presets (`penAndWash`, `engraving`, `sketchOnly`, `handDrawn`); drop down to `Figure` + Lab libraries when composing multi-panel grids, custom algorithmic constructions, or algebraic geometry proofs.

## Minimal Examples

### The `z=xy` example

These Lab/Picture examples run from a checkout. Newly qualified release candidates also provide the matching `mathdraw-lab-<runtime-version>-source.tar.gz` when listed in that candidate’s SHA256SUMS; older published archives (including the original v0.2.0) do not have this kit. The runtime tarball and standalone Core/Plain package alone do not include Lab. Extract the Lab kit into a writable directory, install GHC/Cabal and `network`, and put the installed `mathdraw` CLI on PATH (or set `MATHDRAW_DAEMON` to the daemon binary). PDF publication via the Lab runner needs qpdf; for SVG use `-o saddle_xy.svg`.

The kit includes this `saddle_xy.hs`:

```haskell
import MathDraw.Lab.Picture

figure :: Figure
figure = picture3d [view 60 30] $ do
  surface [domain2 (-2, 2) (-2, 2), fill teal]
    (\x y -> x * y)
```

```bash
lab/scripts/mathdraw-lab saddle_xy.hs -o saddle_xy.pdf
```

![](assets/mwe/saddle_xy.webp)

### Declarative 3D with `MathDraw.Lab.Picture` (Level 4)

Save as `saddle.hs`:

```haskell
module Main (main) where

import MathDraw.Lab.Picture
import MathDraw.Lab.Runner (runFigure)

scene :: Figure
scene = picture3d [size 280 220, view 58 28, lighting studio] $ do
  surface [domain2 (-1.8, 1.8) (-1.8, 1.8), fill teal] (\x y -> 0.42 * x * y)
  plane   [glass 0.42, fill skyBlue, extent 2.1] (0, 0, 0) (0, 0, 1)
  draw    [red, thick, arrow] $ (0, 0, 0.25) .-- (1.45, -1.10, 1.25)
  sphere  [fill orange] (0, 0, 0.72) 0.28
  node    (-1.45, -1.15, 1.55) "$z = 0.42xy$"

main :: IO ()
main = runFigure "saddle.pdf" Nothing scene
```

```bash
# Start the matching mathdraw daemon in another terminal first.
# Cabal resolves the two local packages from lab/. The program writes lab/saddle.pdf.
(cd lab && cabal build --offline lib:mathdraw-lab && cabal exec -- runghc -package=mathdraw-lab ../saddle.hs)
```

![](assets/mwe/saddle.webp)

### Functional Composition with `MathDraw.Plain` (Level 2)

Save as `sphere.hs`:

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

```bash
# From a checkout or a Core/Plain starter project, with the matching daemon running:
cabal build --offline lib:mathdraw
cabal exec -- runghc -package=mathdraw sphere.hs
```

![](assets/mwe/sphere.webp)

## Key Capabilities

- **Post-projection selection & rewriting (`transformBox`)**: Select projected ink by layout placement, input node, role, or pen, and compose line extraction, simplification, banding, and brush rewrites with `<>` inside a bounded workspace transaction. See [Primitives](docs/manual/en/PRIMITIVES.md) and [Architecture](docs/dev/ARCHITECTURE.md#post-projection-transforms).
- **Native text & glyph geometry**: Output subsetted-font PDFs without TeX, reuse shaped metrics and outlines for curved text or 3D extrusion, and mix LTR/RTL/CJK scripts via Rustybuzz. See [Primitives](docs/manual/en/PRIMITIVES.md) and [Text Studies](lab/evidence/text-studies.md).
- **Unified SVG & PDF visibility**: Both exporters share the same exact coverage calculation and visibility workspace budget (`visibility_budget`, default 512 MiB). PDF Type 4 gradients batch by visible bounds; SVG cancels shared equal-colour edges and reuses glyph outlines. See [PDF Type 4](docs/dev/PDF_TYPE4.md) and [SVG](docs/dev/SVG.md).
- **Interactive 3D export (GLB)**: Export 3D scenes as portable glTF binary assets, preserving mesh geometry, vertex colours, materials, and spatial transformations for interactive inspection and integration with external 3D tools.
- **Pure-vector animation (MDVA & HTML)**: Export high-frame-count animations as compact MDVA files or standalone interactive HTML documents. Reusable prepared scenes, shared vector resources, and compressed frame data enable efficient animation playback while preserving resolution-independent graphics.
- **Multi-format animation output**: Export animations as native SMIL SVG, MDVA, standalone HTML, or offline-rendered MP4, covering vector-native presentation, browser-based playback, and conventional video workflows.
- **Versatile graphics capabilities**: Powered by a Rust geometry and visibility kernel with a Haskell frontend, MathDraw supports parametric and implicit surfaces, analytic automatic differentiation, surface–surface intersection (SSI), 3D solid booleans, plane cuts, exact hidden-line removal (HLR), and surface UV wrapping. Its native vector pipeline combines geometric precision with expressive rendering, including Gouraud shading, transparency, and post-projection graphics transformations.

## Output Formats

MathDraw supports multiple output formats for different publication, presentation, and visualization workflows.

| Format | Representation | Typical use |
| --- | --- | --- |
| PDF | Native vector graphics | Papers, textbooks, and print publication |
| SVG | Scalable vector graphics | Web graphics and vector editing |
| GLB | Interactive 3D geometry | Model inspection and external 3D workflows |
| MDVA | Compact vector animation | High-frame-count vector sequences |
| HTML | Standalone interactive animation | Browser-based playback and presentation |
| SMIL SVG | Self-contained vector animation | Lightweight animated illustrations |
| MP4 | Raster video | Conventional video playback and distribution |

## Installation & Quick Start

**Requirements**: to build the locked Rust workspace on Linux x86-64, Rust/Cargo **1.92.0** or later (edition 2021; the locked `hayro-svg` dependency itself requires 1.92). The binary installer needs Python 3.10+, not Rust. To use the Haskell source frontend, also install GHC (9.0+), Cabal (3.6+) and the `network` package.
**Optional for core rendering**: LaTeX (`dvisvgm`) or Typst for formulas, Giac (`giac`) for symbolic singularities, and FFmpeg (`librsvg` + `libx264`) for MP4 export. Lab PDF publication and bookmarked compendiums require qpdf; Lab SVG publication does not.

```sh
# 1. Build the Rust engine, daemon, and CLI
cargo build --release --workspace --locked

# 2. Start the daemon (default socket: /tmp/mathdraw-daemon.sock)
./target/release/mathdraw daemon &

# 3. Run the 2D quickstart example (outputs review/quickstart_2d_demo.pdf and .svg)
cabal run --offline exe:quickstart-2d-demo
```

To assemble the full bookmarked review compendium (`review/mathdraw_demos.pdf`, 146 pages):

```sh
python3 -B scripts/assemble_review.py --run --strict --full --animations sample
```

The Linux x86-64 candidate package targets Ubuntu 24.04 (glibc 2.39). The packager checks every executable's ELF architecture, dynamic loader and GLIBC requirements, then installs and runs the staged core profile before writing archives. This gate applies to **new candidates**, not older upstream downloads. On WSL2 check the Linux distribution's `getconf GNU_LIBC_VERSION`; native Windows, macOS, WSL2 and older Linux distributions are not release-tested targets. Do not replace system glibc to run an older artifact.

For newly qualified release tarballs (`mathdraw-*-linux-x86_64.tar.gz`), verify `SHA256SUMS`, run `python3 install.py --prefix "$HOME/.local"`, and run `mathdraw --check`. The default install/activation profile is **core**: it opens two private daemon sessions and checks real geometry and PDF/SVG/GLB output without requiring Giac, GHC or typesetting tools. It makes no claim about unrequested capabilities. Select `--profile symbolic|typeset|haskell|animation` on the installer or self-check when that additional capability matters. `--strict` is an alias for `--profile full`: all capabilities must pass before activation.

## Live Preview

`mathdraw-lab` includes a built-in watch mode for live-reloading figures as you edit:

```sh
lab/scripts/mathdraw-lab saddle_xy.hs --watch --preview -o saddle_xy.pdf
```

- **Dependency-aware incremental rebuilds**: Tracks the source file and its local module imports via `ghc -M` (including nested helper modules) against a persistent daemon session.
- **Atomic publishing & viewer friendly**: Stages and atomically replaces the output on each save—retaining the last valid file on compile errors—so auto-reloading PDF/SVG viewers (such as Zathura, Evince, or Okular) refresh cleanly. Pass `--preview` to open the output automatically after the first successful render.
- **Common options**:
  - `--both` — export `.pdf` and `.svg` together in one daemon session
  - `--target <name>` — watch a specific top-level `Figure` binding (default: `figure`)
  - `--opt-level 0|1` — GHC optimization level (`0` for fast 2D edit loops; `1` for dense 3D scenes)
  - `--poll-ms <ms>` / `--debounce-ms <ms>` — polling and coalescing intervals (default: `80`)
  - `--on-render <cmd>` — invoke a command (without shell expansion) with the output path after each publish

Because `mathdraw-lab --watch` invokes `ghc -M` (~161–175 ms) and `ghc --make -O0` (~619–690 ms) on every save, warm edits typically take ~0.8–1.3 s end-to-end for 2D plots and ~1.5 s for dense 3D scenes—even though daemon rendering for 2D is only ~7 ms. For sub-20 ms 2D iteration (and ~154 ms for the 3D torus-knot benchmark), evaluate `runFigure` inside a persistent GHCi session (`:r` + `runFigure` in `cabal repl`, or via `ghcid --test=...` directly in GHCi rather than shelling out to single-shot `mathdraw-lab`).

See [Lab README](lab/README.md), [Quickstart](docs/manual/en/QUICKSTART.md), and [watch benchmarks](lab/evidence/watch.md) for full measurements and phase breakdowns.

## CLI & Shipped Binaries

Prebuilt releases install three binaries under `<prefix>/libexec/mathdraw/<version>/` and expose the unified `mathdraw` CLI at `<prefix>/bin/mathdraw`:

- **`mathdraw`** — main CLI entrypoint (the only binary users normally invoke).
- **`mathdraw-daemon`** — rendering and geometry daemon (launched by `mathdraw daemon`, or callable directly).
- **`mathdraw-cas-worker`** — isolated Giac symbolic worker (lazily spawned by the daemon on the first symbolic request).

Common `mathdraw` commands:

```sh
mathdraw --version                                          # Print binary, Core RPC, and CAS protocol versions
mathdraw --check [--profile core|symbolic|typeset|haskell|animation|full]  # --strict selects full
mathdraw daemon [--socket PATH] [--max-cache-mb 512] [--max-transform-mb 512]  # Start the geometry & rendering daemon (default socket: /tmp/mathdraw-daemon.sock)
mathdraw wrap-html anim.mdva anim.html [--title "My Anim"]  # Bundle an MDVA vector animation into a standalone offline HTML player
```

## Repository Layout

| Directory | Contents |
| --- | --- |
| `crates/` | Rust geometry engine (`mathdraw-core`), exporters (`mathdraw-export`), daemon (`mathdraw-daemon`), CLI, and Giac CAS worker |
| `haskell/` | Pure Haskell2010 `MathDraw.Core*` and `MathDraw.Plain` library and test suite |
| `lab/` | High-level domain libraries (`MathDraw.Lab.*`: `Picture`, `Euclid`, `GeometricScene`, `WuProver`, `Sketch`, themes) and demos |
| `examples/` | `plain/` (everyday & stress demos), `core/` (raw primitive demos), `rust/`, and `cas/` |
| `docs/` | Bilingual user manuals (`manual/en/`, `manual/zh-CN/`), developer docs (`dev/`), and shared figures (`assets/`) |

## License

MathDraw is licensed under the **GNU General Public License v3.0 or later ([GPL-3.0-or-later](LICENSE))** (Copyright © 2026 [zongpingding](https://github.com/zongpingding)).

- Graphical outputs produced with MathDraw (PDF, SVG, GLB, MDVA, MP4) are not covered by the GPL and may be used freely for academic papers, textbooks, or commercial publication.
- Bundled fonts (`assets/text/` and Liberation Sans) retain their respective open font licenses; see `packaging/licenses/`.

## Acknowledgments

- **VTK Gallery**: The [VTK Image Gallery](https://vtk.org/vtk-in-action/#image-gallery) served as a source of visual inspiration for several MathDraw examples.
- **Luadraw**: Many 3D geometry and surface examples are inspired by Patrick Fradin's [luadraw](https://github.com/pfradin/luadraw) manual.
- **Core Rust dependencies**: [Manifold](https://github.com/elalish/manifold) / [manifold-rust](https://github.com/larsbrubaker/manifold-rust) (3D booleans), [iOverlay](https://github.com/iShape-Rust/iOverlay) & [earcutr](https://github.com/frewsxcv/earcutr) (2D boolean/clipping & triangulation), [Parry](https://github.com/dimforge/parry) (spatial queries & HLR), [pdf-writer](https://github.com/typst/pdf-writer), [Rustybuzz](https://github.com/harfbuzz/rustybuzz), [subsetter](https://github.com/typst/subsetter), `ttf-parser`, `kurbo`, and Liberation Sans.
