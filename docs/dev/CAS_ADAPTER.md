# External CAS Adapter Protocol (CAS 2)

Users can supply a trusted local executable that reads from `stdin` and writes to `stdout` using UTF-8 JSON Lines (Protocol v2) to communicate with `mathdraw-daemon`. Diagnostics may be written to `stderr`. MathDraw uses its own wire protocol rather than WSTP; Haskell clients continue to request implicit surface intersections over the standard MessagePack session.

## Running the Reference Example

The repository includes a [Python reference adapter](../../examples/cas/cas_adapter.py) that forwards transparently to a second real Giac worker while reporting backend name `example-giac`. It demonstrates Protocol v2 framing and process lifecycle. To integrate another CAS, replace the worker forwarding logic with your backend's mathematical solver.

```bash
cargo build --release --locked --workspace
export MATHDRAW_CAS_WORKER="$PWD/target/release/mathdraw-cas-worker"
adapter="$PWD/examples/cas/cas_adapter.py"
target/release/mathdraw --check --strict --cas-adapter "$adapter"
target/release/mathdraw daemon --cas-adapter "$adapter"
```

In installed releases, the example lives at `<prefix>/share/mathdraw/<version>/cas_adapter.py` (point `MATHDRAW_CAS_WORKER` at `<prefix>/libexec/mathdraw/<version>/mathdraw-cas-worker`; custom implementations do not need this variable). Only absolute executable paths are accepted. The adapter runs with the current user's privileges; keep the adapter and its children in the original process group.

## Wire Contract (Protocol v2)

Each request and response occupies one LF-terminated line and must be flushed promptly. Each worker process handles requests serially, shuts down and reaps its child processes on EOF, and exits cleanly. Do not write prompts or progress text to `stdout`. Maximum frame size is 1 MiB including newline. Each pair of lines below shows a request followed by its response:

```jsonl
{"v":2,"id":"1","op":"hello"}
{"v":2,"id":"1","ok":true,"result":{"backend":"my-cas","version":"1.0","expression_schema":1,"ops":["ssi.singularities","expr.differentiate"]}}
{"v":2,"id":"2","op":"ssi.singularities","timeout_ms":1500,"args":{"variables":["x","y","z"],"equations":["x^2+y^2+z^2-4","(x-1)^2+y^2-1"]}}
{"v":2,"id":"2","ok":true,"result":{"points":[[2,0,0]],"completeness":"candidates_only"}}
{"v":2,"id":"3","op":"expr.differentiate","timeout_ms":1500,"args":{"expr":"x^3 + 2*x","var":"x"}}
{"v":2,"id":"3","ok":true,"result":{"expr":"((3*(x^2))+2)","completeness":"exact"}}
```

- **Version & Handshake**: `v` is always integer `2`. `id` is an opaque string echoed verbatim. After spawning a subprocess, the daemon sends `hello` (omitting `args` and `timeout_ms`). The response must return non-empty `backend`, `version`, `expression_schema: 1`, and a non-empty `ops` list of supported operations. Bump `version` and restart the daemon when changing solver settings.
- **Canonical Expression Schema (`expression_schema: 1`)**: Expressions use a bounded canonical AST supporting finite integers/decimals (including scientific notation), constants `pi` / `e`, ASCII identifier variables, parentheses, unary `-`, `+ - * / ^`, and unary `sin cos exp sqrt`. Hard limits: `16 KiB` source, `2048` tokens, `1024` AST nodes, max depth `64`. Both daemon and official worker parse and re-emit parenthesized canonical form rather than evaluating arbitrary script text.
- **`ssi.singularities`**: `equations` holds two LHS expressions set equal to zero with fixed variable order `["x","y","z"]`. Solve for isolated real points where both surfaces vanish and the cross product of their gradients vanishes. Return up to 4096 points of 3 finite numbers each, with `completeness` set to `"exact"` or `"candidates_only"` (the official Giac worker returns `"candidates_only"`). Clients reject `"incomplete"` as a solve failure. All candidates are re-verified in `mathdraw-core::validate_ssi_singularity_candidates` for equation residuals, gradient alignment, tolerance deduplication, and bounding-box filtering. Return a solve error when derivatives are undefined on the boundary, solution sets are positive-dimensional, or reliable numericization fails.
- **`expr.differentiate`**: Differentiate canonical `expr` with respect to ASCII variable `var`, returning canonical `expr` and `completeness` (`"exact"` for Giac).
- **Error Model & Lifecycle**: Valid empty solutions return `{"v":2,"id":"3","ok":true,"result":{"points":[],"completeness":"candidates_only"}}`. Failures return `{"v":2,"id":"4","ok":false,"error":{"code":"SOLVE_FAILED","message":"No finite point list"}}`. Standard error codes: `VERSION`, `UNSUPPORTED`, `INPUT`, `START_FAILED`, `SOLVE_FAILED`, `TIMEOUT`, `TRANSPORT`. Non-fatal errors (`UNSUPPORTED`, `INPUT`) keep the healthy subprocess alive; `TIMEOUT`, `TRANSPORT`, version mismatch, or malformed frames terminate the adapter process group and re-handshake on the next call.
- **Unified Deadline & Capability Routing**: `timeout_ms` is the remaining total time budget. The client tracks a single `Instant` deadline across custom adapter + Giac fallback (never doubling the timeout). Operations not advertised in `ops` route directly to the primary Giac backend. Global default is `1500 ms` (overridable via `--cas-timeout-ms` and per-call `ssiTimeoutMs`).

## Implementation Steps

1. Keep a persistent process reading lines and dispatching serially. Start your solver engine and respond to `hello` with `v: 2`, `expression_schema: 1`, and actual supported `ops`.
2. Parse canonical expressions into your CAS representation. For `ssi.singularities`, solve $f = 0$, $g = 0$, and $\nabla f \times \nabla g = 0$ for isolated real roots, reporting an honest `completeness` value. For `expr.differentiate`, return simplified canonical syntax.
3. Enforce an internal solver timeout leaving margin for serialization. Log diagnostics to `stderr`. Test headless. Close solver handles and reap child processes on EOF while staying in the managed process group.
4. Validate handshake and consecutive solves with `mathdraw --check --cas-adapter /absolute/path` (`--strict` selects the full profile, including Haskell and both formula backends). Run protocol regressions with `cargo test --release -p mathdraw-cas-worker`.

## Health Checks, Lazy Start & Fallback

- **Lazy Startup**: `mathdraw daemon` does not block numerical/geometry sessions waiting for Giac or custom CAS startup; CAS workers spawn lazily on the first symbolic request. Explicit symbolic verification uses `mathdraw --check --profile symbolic [--cas-adapter /PATH]`. Bare `--check` is the core profile and does not start Giac.
- **Symbolic profile matrix**: Bypasses the SSI cache and runs four sequential requests per worker (numerical fallback does not count as success):

| Zero Level Sets | Expected Points |
| --- | --- |
| `x^2+y^2+z^2-4`, `(x-1)^2+y^2-1` | `(2, 0, 0)` |
| `z`, `(x^2-1)^2-y^2` | `(-1, 0, 0)`, `(1, 0, 0)` (any order) |
| `z`, `x^2+y^2-1` | empty |
| Repeat of first pair | `(2, 0, 0)` |

Runtime fallback order: custom adapter (if it advertises the `op`) → Giac → numerical SSI. Only valid results from the preferred backend (including valid empty solutions) are cached; cache keys include `require_symbolic` and solver version so degraded results never satisfy a later `require_symbolic = true` call. Inspect `[CAS]` daemon logs to trace calls, cache hits, errors, and fallbacks.

### Protocol v2 Decoding & Version Checks

- **Strict Decoding & Mandatory `completeness`**: `Hello`, `SsiResultPayload`, and `DiffResultPayload` use `#[serde(deny_unknown_fields)]`, rejecting unknown fields, missing `completeness`, mismatched payloads, and `completeness = "incomplete"` (mapped to `SOLVE_FAILED`), forwarding `SsiCompleteness` into the daemon cache and Haskell `SsiResult`.
- **Atomic Handshake, Frame Cap & Shared Deadline**: `connect()` replaces the active handle only after full handshake success; outbound frames are capped at `<= 1 MiB`; all fallback stages share one `Instant` deadline without fabricating minimum millisecond budgets after expiry.
- **Single Version Source**: `mathdraw --version` prints the unified engine, Core RPC, and CAS protocol versions; `scripts/package_release.py` reads this output dynamically for `manifest.json`, and both `mathdraw --check` and installed `runtime.rs` validate against the same protocol version.
