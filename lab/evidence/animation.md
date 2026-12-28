# Animation & 300-Frame Long-Run Evidence (`lab/evidence/animation.md`)

Run date 2026-12-29

Work: `16 OrbitMotion` (`lab/demos/OrbitMotion.hs` + `MathDraw.Lab.Animation`)
Session model: Single `prepareRig` (`TransferToParent preparedResource`), per-frame `C.withScope C.ReleaseAll`, dual `.pdf` + `.svg` shipout.

## 1. Out-of-Order & Repeat Frame Consistency

| Frame Index | Sequential `[0,150,299]` SVG SHA | Out-of-Order `[299,150,0]` SVG SHA | PDF Page Size | Match |
|---|---|---|---|---|
| 0 | `2a42f9f17720` | `2a42f9f17720` | 248 x 218 pts | EXACT |
| 150 | `724fdc3862b7` | `724fdc3862b7` | 248 x 218 pts | EXACT |
| 299 | `597547d4947e` | `597547d4947e` | 248 x 218 pts | EXACT |
| 0 (repeat after 299) | `2a42f9f17720` | `2a42f9f17720` | 248 x 218 pts | EXACT |

## 2. Contract & Resumable Manifest Checks

- `measurePreparedFrame` across representative frames `[0, 150, 299]`: **PASS** (valid non-empty ink bounds).
- Duplicate `FrameUpdate` on `"planet"` in same frame: **PASS** (`LAB_DUPLICATE_NODE_UPDATE`).
- Unknown prepared node `"comet"`: **PASS** (`LAB_UNKNOWN_NODE_NAME`).
- Non-finite `Transform3D` (`NaN`): **PASS** (`LAB_INVALID_TRANSFORM`).
- 12-frame smoke + `manifest.tsv` resume: deleted `frame_004.pdf` and `frame_009.svg` -> reconciled and re-rendered **only 2 frames (`[4, 9]`)**, skipping the 10 intact frames.

## 3. 300-Frame Single-Session Long Run (600 Files: 300 PDF + 300 SVG)

### External OS & Wall-Clock Measurements
- **Total wall time (300 frames, dual PDF+SVG)**: **41.58 s** (mean **138.6 ms/frame**)
- **Per-frame delta distribution**: median **135.0 ms**, p95 **165.0 ms**, min **115.0 ms**, max **193.0 ms**
- **Daemon RSS (`VmRSS`)**: before = **25.6 MiB**, after 300 frames = **10.4 MiB**, max sampled = **27.1 MiB**, OS peak (`VmHWM`) = **27.1 MiB**
- **Output footprint**: 300 PDFs = **7466.4 KiB** (24.9 KiB/frame), 300 SVGs = **28008.7 KiB** (93.4 KiB/frame)

### Daemon `MATHDRAW_PROFILE=1` Excerpt
```text
profile request_bytes=536 decode_us=9 dispatch_us=352826 export_us=352826
profile entries=9 own_bytes=7088588 shared_bytes=1680 root_pins=0 local_pins=6
profile request_bytes=486 decode_us=10 dispatch_us=165308 export_us=165308
profile entries=3 own_bytes=869292 shared_bytes=1680 root_pins=0 local_pins=0
profile request_bytes=23 decode_us=4 dispatch_us=31 session_us=31
profile entries=3 own_bytes=869292 shared_bytes=1680 root_pins=0 local_pins=0
profile request_bytes=15 decode_us=0 dispatch_us=6 session_us=6
profile entries=3 own_bytes=869292 shared_bytes=1680 root_pins=0 local_pins=0
```

## 4. Supported vs Rebuild-Required Capabilities

- **In-place `NodeUpdate` (zero rebuild)**: absolute rigid `Mat4` pose (`translate3d`, `rotate3d`, `rotateAxis3d`, composed via `Motion`) and whole `MaterialSpec` replacement (unset inherits prepared state).
- **Requires scene rebuild**: non-rigid scaling, topology changes, dynamic curves, and visibility toggling.
