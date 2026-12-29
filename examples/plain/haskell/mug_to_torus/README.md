# Mug-to-Torus — Haskell 3D Scene

Outputs a 60 fps × 10 s round-trip animation (600 frames) by default on a 960 × 720 pt canvas (988 × 748 pt with margins). Shares the same deformation approach as the [Rust path version](../../../rust/examples/mug_to_torus/README.md), delegating shading and hidden-line removal to MathDraw's 3D renderer.

- [MugSurface.hs](MugSurface.hs) joins handle and wall with shared vertices, solves harmonic coordinates, and runs two Catmull–Clark subdivisions. The base rises, the cavity closes, and the surface unfolds into a torus while UV lines ride the same mesh.
- [MugToTorus.hs](MugToTorus.hs) reuses topology via `meshUpdateVertices`. `stackBoxes` composites two shadows with the projected scene; `transformBox` strips panel borders, builds 16 luminance bands with `makeBands`, and simplifies curves/outlines with `transformLines rdoGrid rdoRim`.

## Build

Run from the repository root (built standalone via Lab's Cabal project, separate from regular static demos):

```sh
cargo build --release --locked --bin mathdraw --bin mathdraw-daemon
mkdir -p target/mug-haskell-example
(
  cd lab &&
  cabal build lib:mathdraw-lab &&
  cabal exec -- ghc -O2 -threaded -rtsopts -with-rtsopts=-N -Wall -Werror -XHaskell2010 \
    -package mathdraw -package mathdraw-lab -package array -package containers \
    -i../examples/plain/haskell/mug_to_torus -outputdir ../target/mug-haskell-example \
    ../examples/plain/haskell/mug_to_torus/MugToTorus.hs -o ../target/mug-haskell-example/mug
)
```

## Export

Start `target/release/mathdraw daemon` from the repository root, then run in another terminal (matching `MATHDRAW_SOCKET` if customized):

```sh
export MATHDRAW_BIN="$PWD/target/release/mathdraw"
target/mug-haskell-example/mug
```

Each run writes paired `.mdva` and self-contained `.html` files (overwriting prior outputs). `sample` mode also writes `sample_frame0.pdf` and `sample_frame0.svg` for three-backend parity verification.

| Argument | FPS × Duration | Frames | Pipeline | Output Stem |
| --- | --- | ---: | --- | --- |
| *(none)* | 60 fps × 10 s | 600 | Layered RDO (`stackBoxes` + `transformBox` + `GOP=60`) | `review/mdva-mug-60fps/mug` |
| `full` | 60 fps × 20 s | 1200 | Layered RDO (`stackBoxes` + `transformBox` + `GOP=60`) | `review/mug-haskell/full` |
| `raw` | 60 fps × 20 s | 1200 | Raw Gouraud facets (half-pt coords + `GOP=60`) | `review/mug-haskell/raw` |
| `compact` | 30 fps × 10 s | 300 | Layered RDO (`stackBoxes` + `transformBox` + `GOP=60`) | `review/mug-haskell/compact` |
| `sample` | 1 fps × 20 s | 20 | Layered RDO + frame-0 static PDF/SVG | `review/mug-haskell/sample` |

Every profile samples `t = k / frames` without duplicating frame 0 at the end. On the 20-frame sample, Haskell MDVA is 145,983 bytes and HTML is 219,637 bytes (vs. Rust 77,677 / 141,573 bytes; MDVA is 6,165 bytes above 1.8×, accepted within margin). See [Performance Baseline](../../../../docs/dev/ARCHITECTURE.md#performance-baseline).
