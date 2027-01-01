# Correctness, Release and Agent Integration Repair Plan

Baseline: fork main `a2c8790079b29cc9bdd2015cf7fc29b95a807c67`. The earlier audit
exercised upstream `66b877f5a14d8cb2afe2022eb0a0d6438a4e419f`. Keep the fork's
intervening Picture/AboveFills/color work. Reproduce on the active baseline;
do not infer a regression from an older snapshot alone.

This is an ordered, testable repair programme, not a declaration that every
item is already implemented. Retain the Haskell2010/Rust composition boundary,
the frozen Core API and the current RPC version unless a deliberately
reviewed protocol change is required. The project remains a mathematical
publication tool, not a certified global geometry oracle or physical solver.
The existing [architecture guide](ARCHITECTURE.md) governs implementation.

## Delivery gates

- Each logical change uses the fork's Chinese Conventional Commits policy,
  with a regression that fails before the fix and passes afterwards. Preserve
  unsupported or unavailable checks as such, rather than silently skipping
  them and calling the result passed.
- Do not modify the upstream project or rewrite existing fork history; apply
  on top of the current fork tip. Test all changes together before advancing
  the remote ref; if the head advances, reconcile before attempting a push.
- Keep source, generated data, mathematical truth and visually rendered
  output distinct. Do not mark a failed artifact complete or treat sampled
  absence as mathematical non-existence.
- Use exact dependency locks, separated build products, documented minimum
  environments, reproducible commands and a compact verification record.
- A release package is not validated merely because its archive opens.
  Test executable loading, a real rendering, failure rollback, and profile
  availability independently. Never overwrite a last valid result on failure.

## Workstream A: geometry invariants

| ID | Defect / repair target | Required acceptance |
| --- | --- | --- |
| G1 | Ambiguous bilinear marching-squares cells use center average instead of the saddle topology. Use a robust asymptotic decider with a deterministic exact-zero convention. | Original asymmetric false merge `[-10,4,4,-1]`, reverse case `[-8,32,1,-8]`, sign/mirror and scale controls, near-cancellation and finite extreme cases; preserve valid unaffected contours. |
| G2 | Absolute triangle-degeneracy thresholds remove uniformly small valid isosurfaces. Use local scale-relative degeneracy testing. | 2x2x2 affine plane at multiple scales; verify topology plus area against analytical values, distinguish degenerate/no-crossing outcomes. |
| G3 | Discrete surface intersection may miss seedless components. Keep sampled results explicitly non-certified, expose bounded diagnostics where possible. | Sphere/plane small-circle case at coarse/fine grids, residuals/limits, ordinary empty and singular cases. Do not claim global completeness just from finer sampling. |
| G4 | Incomplete parameter grid can produce an empty successful handle. Validate dimensions, finite samples and ranges at the interface; do not silently change public frozen signatures. | 2x2 with 3/4 points, malformed dimensions and nonfinite samples; reject invalid before cache/handle registration; retain legitimate mesh. |
| G5 | UV evaluation and partials disagree on small spans. Share coordinate / range semantics. | Position must match across both APIs under rescaling, endpoints and reversed parameter intervals as supported; reject undefined/invalid where appropriate. |

## Workstream B: Haskell scientific semantics

- M1: fixed-step sampling can alias high-frequency functions. Preserve existing
  drawing defaults for compatibility unless explicitly superseded. Expose
  limitations or bounded adaptive choices with sample-budget evidence; finite
  sampling cannot certify an arbitrary black-box function.
- M2: distinguish true derivatives from protective endpoint fallbacks. Retain
  compatibility with the frozen historical Dual interface while making strict
  derivative/domain failures explicit in an opt-in checked API; exercise
  sqrt/asin endpoints, nonsmooth points and valid interior functions.
- M3: remove absolute-scale normal-direction bias on regular surfaces; test
  scaled and reparameterized tangents, true rank-degenerate inputs.
- M4: an illustrative fixed-step RK4 streamline is not a validated ODE solution.
  Document stability/step-size assumptions and test a stiff decay counterexample;
  defer a full adaptive solver unless justified by the architecture.
- M5/M6: preserve symbolic-prover statuses and typesetting/units scope. Do not
  turn an unproved or conditional statement into a proof; distinguish physical
  placement from normalized illustrative geometry.

## Workstream C: release and tooling

| ID | Implementation scope | Gate |
| --- | --- | --- |
| F1 | Establish explicit Linux runtime baseline and build/ELF symbol-version gate. | Native release binaries load and report versions on the declared oldest test target; exercise render smoke; no claim on an untested OS. |
| F2 | Reconcile declared Rust MSRV with the complete locked nonoptional dependency graph. | Locked build with the declared toolchain; latest build separately. |
| F3 | Core rendering must be installable without necessarily having optional symbolic/typesetting backends. | No-Giac core profile verified, requested unavailable feature fails clearly, installation failure preserves previous valid installation. |
| F4 | Align distribution with actual documented Lab/Picture entry points. | Matched source kit or explicit checkout-only workflow, validate real invocation; no misleading packaged feature declaration. |
| F6 | CI and dependency inventory, channel-specific compatibility. | Source/release checks and logs have separate pass/fail/skip statuses, actual release candidate gated before publishing. |

## Workstream D: trusted output / evidence

- F5 (highest severity): replace prefix-only SVG/PDF success with a structural
  gate. Verify invalid/truncated ordinary documents are rejected, valid
  documents pass, failed publish preserves previous bytes; failure is visible.
- Bitmap import/playback: missing or undecodable required image must cause
  explicit incomplete/error state, not successful output. Test an ordinary
  invalid/malformed resource and a normal one.
- A future Agent adapter should expose a bounded capability manifest and
  typed, read-only inspect/validate/export operations; bind geometry inputs,
  requested parameters, output format and immutable artifact hashes.
  Use existing API and rendering outputs. Keep arbitrary script execution,
  unrestricted filesystem access and unverified external services out of the
  automated adapter. Do not add a new DSL or general-purpose daemon as part of
  these targeted fixes. A separate design/benchmark is required before
  promising end-to-end Agent integration or claiming shorter/token-efficient
  workflows.
- Validate actual geometry and numerical evidence before aesthetics. UI
  previews and generated SVG/PDF hashes are not proofs of math or engineering
  semantics; publish distinctly labelled source/runtime/model evidence.

## Order and integration

1. Repository-only commitlint and local/CI validation (no change to production
   crate/library dependencies).
2. Independent correctness fixes and regressions (G1–G5, M1–M6 where feasible).
3. Artifact gates and release compatibility/optional profile validation.
4. Combined locked Rust, Haskell, Python, Lab, hygiene and release checks.
   Record exact tool versions and unavailable environment-specific gates.
5. Subsequent Agent capability/evidence integration and real publication
   benchmarks only when core correctness and artifact validation are in place.

Full production-level cross-platform runtime, complete implicit-surface
intersection, precise arbitrary-function sampling, broad symbolic theorem
validation and generalized rendering correctness are separate long-running
research/verification tasks. Their unresolved scope stays explicit rather
than being included in a successful fix count.
