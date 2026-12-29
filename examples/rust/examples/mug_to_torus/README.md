# Mug-to-Torus (Rust Path Edition)

Run from the repository root:

```sh
cargo run --locked --release -p mathdraw-examples --example mug_to_torus
```

Open `review/mug-to-torus/mug.html` for offline playback (20 s at 60 fps by default, with timeline scrubbing and scroll zoom). `mug.mdva` holds the standalone frame stream alongside six keyframe SVGs named by second. Append `-- 3` for a quick low-FPS preview.

- `surface.rs` describes cavity, rim, base, and handle in one closed mesh with shared connection rings, applies three Catmull–Clark subdivisions, raises the base while closing the cavity, and unfolds via harmonic coordinates into a torus.
- Local U/V curves ride the original quad mesh throughout the deformation, preserving density variation across the torus while the camera oscillates gently to reveal the handle hole.
- `drawing.rs` performs orthographic projection, hidden-line clipping, and layered color banding; `fit.rs` applies mixed polyline/cubic-Bezier fitting; `main.rs` hands vector paths to MathDraw's `Overlay2DLayer`, `MdvaFileWriter`, and `write_self_contained_html` without any video encoder.

Run `cargo test --locked --release -p mathdraw-examples --example mug_to_torus` to verify edge pairing, Euler characteristic, and local facet orientation across deformation samples (this does not prove global self-intersection freedom).

The default 1,200-frame loop uses 18 highlight-weighted perceptual bands (`0.50 pt` mixed fit, filtering `< 0.5 pt²` micro-rings), 8 exact 4-cubic shadow ellipses, continuous polyline stitching for visible grid/outline edges (`0.25 pt` micro-gap bridging) with selective cubic fitting (`0.30 pt` grid / `0.24 pt` silhouette), and `I32PlanarDelta` at scale `2.0` (`0.5 pt`). Compare with the [Haskell 3D Scene edition](../../../plain/haskell/mug_to_torus/README.md) and see [MDVA Design & Encoding](../../../../docs/dev/ARCHITECTURE.md#mdva-design-and-encoding).
