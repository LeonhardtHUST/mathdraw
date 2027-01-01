# Repair evidence and remaining validation gates

Base: fork `a2c8790079b29cc9bdd2015cf7fc29b95a807c67`. Results below identify
what was actually exercised on the Linux development host. They are not a
declaration that all deployment, symbolic, visual or scientific cases pass.

## Independent repair regressions

| Area | Native / actual evidence | Boundary |
| --- | --- | --- |
| Bilinear region topology | Original asymmetric false merge/split produced 1 and 2 connected components instead of 2 and 1; patched native tests pass. | Piecewise-linear contour approximation, not globally exact implicit geometry. |
| Scaled isosurfaces | 19 region tests, 5 scale tests and 7 existing field3 cases passed (31 total); all 10 new tests failed in the old code. Selected scales from 1e-200 to 1e200 retain orientation, topology and normalized plane area. | No guarantee for arbitrary ill-conditioned or unsampled fields. |
| UV and parameter grid | 2 UV native regressions; checked constructor, registration and v14 MessagePack request path passed 3 checks with invalid inputs and valid 2x2 square. | Wire tests exercise real framing through an in-memory transport, not the OS Unix socket. Legacy Rust constructor compatibility preserved; prefer the checked variant. |
| Sampled SSI | 2 native cases pass. A small circle is undetected at grid 4, detected at grid 32; reports 12 seeds / 31 vertices with normalized vertex residual about 4.51e-17 in that case. | A sampled-none result is not proof of no intersection; vertex residual does not bound the entire curve. |
| Haskell numerical contracts | GHC 9.6.6 / Cabal 3.10.3; ordinary Core/Plain suite and 28 targeted strict numerical checks passed independently. Native OBJ test preserves 10:1 physical size ratio and source locations. | Full Haskell-to-daemon socket session remains a separate gate; legacy display defaults remain. |
| Lab publication | 9 controlled CLI tests: valid PDF/SVG, invalid XML and PDF page structure, source staleness, rollback and successful receipt identity. 8 repository assets accepted by the stronger gate. | Structural validity cannot prove rendering content is mathematically correct. |
| HTML player | Fresh native export wrapper test and offline Chromium 156 differential. Valid two-image frame displays both; corrupted second raster now produces explicit incomplete state, no partially accepted frame. | Not a multi-browser or cross-platform conformance claim. |
| Read-only artifact inspector | 4 independent tests: matching bytes/structure, stale source/artifact, valid digest of malformed SVG, mutation during inspection. | Source hashes are declared identities; a separately supplied source plus artifact does not prove causality. |
| Release compiler and ABI | Independent exact Rust 1.92.0 workspace build and all-target checks after replacing a newer AtomicUsize API. Three actual executable `--version`s under verified Ubuntu 24.04.5/glibc 2.39 loader; real baseline-loader PDF/SVG render inspected. | The full clean operating system runtime and socket sessions are not represented by loader-only checks. |
| Optional profiles and kit | Independent live geometry/render, Giac, LaTeX, Typst and animation checks. Actual failure install retained previous version; staged matching Lab source kit compiled. | Complete qualification blocked on host refusing Unix socket creation. No distribution archive was published for that failed admission. |
| Commit convention | Pinned commitlint packages, local hook positive/negative controls, push-range check and actual hosted checks. | Dependency updates are reviewed, not auto-merged. Strict team commit messages remain required on main; a narrowly scoped Dependabot pull request length allowance only applies after confirming the GitHub bot identity and verified commit signature. Reword the final squash subject within 50 characters. |

## Integrated verification

The combined Rust tree passed all 451 release-profile workspace tests (zero failed and zero ignored) with the actual locked Giac dependency, after the first run identified a missing executable on PATH. The combined locked workspace was also checked and built on exact Rust 1.92.0. Formatting, repository hygiene, Python publication and release-unit tests passed. Independent review found and repaired two additional defects: an inherited CropBox with zero or disjoint effective extent, and finite but incorrect zero derivatives caused by extreme intermediate quantities in CheckedDual. No change turns a numerical or rendering check into a general correctness proof.

## Important remaining gates

- Real AF_UNIX client/server and installer success on a supported Linux/WSL
  host; hosted clean Ubuntu/Debian jobs are configured to exercise these.
  The development host's socket admission failed with EPERM; no security
  boundary was bypassed and no failed release was marked successful.
- Complete output reader, accessibility, typography/glyph mapping and visual
  correctness matrix; publication validation is not a proof of semantics.
- Bounded adaptive sampling and full global SSI certification remain distinct
  research problems. The new diagnostics must not be used as certificates.
- Complete Agent rendering job protocol and benchmark on real authored
  diagrams; the current public receipt and read-only inspector are narrow
  building blocks with explicit input scope and independent structural checks.
- Larger modeling/performance improvements and physical unit semantics
  require domain-specific evidence rather than accepting a pretty picture.

See [REPAIR_PLAN.md](REPAIR_PLAN.md), [AGENT_ARTIFACTS.md](AGENT_ARTIFACTS.md)
and the linked test cases in [ARCHITECTURE.md](ARCHITECTURE.md).
