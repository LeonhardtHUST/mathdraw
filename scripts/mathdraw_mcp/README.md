# MathDraw MCP: three local figure tools

Use this tools-only [MCP stdio](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) adapter when an agent needs a publication figure rather than a daemon session. Binary samples, geometry, and artifact bytes stay off the agent's JSON channel. There is no point-by-point tool loop and no inline base64. No Python packages or network services are required.

## Start one owner/job session

Requires POSIX (e.g. Linux/WSL2), Python 3.11+, a **trusted copy of this source directory**, and a compatible native `mathdraw figure-stream` executable. This adapter requires vertex-scalar and dense-polyline capabilities in addition to the original v1 limits. Older binaries, including the earlier cell-only v1, fail compatibility negotiation rather than silently degrading a figure. Build with `cargo build --locked --release --bin mathdraw`. The local data producer stages a regular, single-link file `inputs/<dataRef>.f64le` on a trusted local filesystem and supplies its expected SHA-256. Restrict the project root to this job; never point it at the home directory or a general shared checkout.

```sh
mkdir -m 700 /absolute/private-job
mkdir -m 700 /absolute/private-job/inputs
python3 -I -B /absolute/mathdraw/scripts/mathdraw_mcp \
  --root /absolute/private-job --mathdraw /absolute/mathdraw/target/release/mathdraw
```

In a packaged release the same adapter is available at
`<prefix>/share/mathdraw/<version>/scripts/mathdraw_mcp`; pass this absolute
directory in place of the checkout directory. The versioned native executable
is `<prefix>/libexec/mathdraw/<version>/mathdraw`. Pin both to the same release
version. The sample `<prefix>/share/mathdraw/<version>/examples/figure-stream/render.py`
and `decay.csv` are also shipped. These optional tools use the installer’s
existing Python 3 runtime (3.11+ for MCP); there are no new package dependencies,
automatic MCP registration, background processes or changes to the default
runtime profile.

For a client with `command` and `args` fields, use the absolute Python executable as `command` and the tokens after `python3` above as `args`. Both paths are trusted **startup configuration**, never tool arguments. Use pipes, not a PTY or socket. Version negotiation supports `2025-11-25`; send `initialize`, then `notifications/initialized`. `tools/list`, `tools/call`, `ping` and `notifications/cancelled` are supported. Tool results are small JSON objects in the standard text content block. Tool errors set `isError:true` and include a stable code; invalid RPC requests use JSON-RPC errors.

| Tool | Arguments | Result |
| --- | --- | --- |
| `mathdraw_capabilities` | `{}` | Live worker compatibility, primitive row layouts, formats, ceilings. |
| `mathdraw_render` | `{dataRef,figure}` | New local figure and JSON receipt: opaque `artifactRef`, root-relative paths, artifact and input digests, byte count, echoed figure and limits of the claim. |
| `mathdraw_artifact_verify` | `{artifactRef,sha256}` | Re-read the saved receipt and output bytes against the original records and independently supplied expected digest. No binary or source returned. |

The file ID is at most 64 ASCII characters; start with an alphanumeric and use only alphanumerics, underscore or hyphen. For example, a producer can stage **two measured points** as follows (toy values below). Hash exactly the little-endian binary rows, not a hex dump or CSV string:

```python
import hashlib, struct
from pathlib import Path
rows = struct.pack("<4d", 0, 0, 1, 1)
Path("/absolute/private-job/inputs/trace.f64le").write_bytes(rows)
print(hashlib.sha256(rows).hexdigest())
```

Send one `tools/call` with `params` as below; replace the placeholder with the producer's printed digest:

```json
{"name":"mathdraw_render","arguments":{"dataRef":"trace","figure":{"version":1,"kind":"polyline2d","format":"svg","sizePt":[360,180],"xRange":[0,1],"yRange":[0,1],"xUnit":"s","yUnit":"V","rows":2,"sha256":"<expected-64-lowercase-hex>"}}}
```

For packed column layouts, literal units, page bounds and display range rules, see the [native v1 contract](../../docs/dev/FIGURE_STREAM.md). A connected line preserves row order; use independent segments for gaps. Choose the correct scalar association and never average nodal quantities or fill holes to fit this tool.

| Figure kind | One f64le row (no padding) |
| --- | --- |
| `polyline2d` | x,y |
| `segments2d` | x0,y0,x1,y1 |
| `triangles2d-scalar` | x0,y0,x1,y1,x2,y2,cellValue (constant per cell) |
| `triangles2d-vertex-scalar` | x0,y0,v0,x1,y1,v1,x2,y2,v2 (one scalar per vertex) |

Both triangle types require `valueRange` and `valueUnit`. Vertex-scalar figures use piecewise-linear **scalar interpolation within each supplied triangle**, depicted in 16 explicit scalar bands (not continuously interpolated colors). They require at least 240 × 144 pt, at most 16,384 rows and at most 131,072 generated polygons. The renderer preserves equal aspect when x/y unit labels match; choose a display range and page size that accommodate it. Capability discovery and vertex-scalar render receipts disclose this representation; neither certifies a solver, mesh, numerical interpolation error, or mathematical correctness.

For a nodal dataset staged as `inputs/field.f64le`, an example descriptor is:

```json
{"name":"mathdraw_render","arguments":{"dataRef":"field","figure":{"version":1,"kind":"triangles2d-vertex-scalar","format":"svg","sizePt":[360,240],"xRange":[0,1],"yRange":[0,1],"xUnit":"mm","yUnit":"mm","valueRange":[298,302],"valueUnit":"K","rows":1,"sha256":"<expected-64-lowercase-hex>"}}}
```

Default figures retain 100,000 rows and 4 MiB input limits (with tighter limits for nodal triangles and wide rows). To explicitly opt into the complete, bounded dense-polyline path, add `"profile":"dense-polyline-v1"` to a `polyline2d` descriptor. It admits at most 500,000 rows and 8 MiB input; no implicit selection, resampling, truncation, averaging, or reduction to a different primitive. It uses the same output byte ceiling and deadline and may fail closed if either is exceeded.

## Boundaries and operation

- Authority is a trusted local project directory, **not** a digest. Only `inputs/` leaf IDs are accepted. Directory descriptors are pinned and leaf symlinks, hard-linked inputs, non-regular files, and traversal are refused. Trusted parent directories, the executable and its installation must not be writable by untrusted principals. This is not a multi-user sandbox, hosted service, or defense against another process running as the same user.
- One active call, no queue, ≤32 KiB per MCP request. Worker negotiation and each ACK are validated. The adapter snapshots ≤4 MiB input by default (≤8 MiB for the explicit dense-polyline profile) and sends integral rows in ≤256 KiB chunks. Output is bounded at 16 MiB; no constant-memory rendering claim. Default worker tool deadline 30 s (startup option `--timeout-seconds 1..120`); use a trusted local filesystem, not a hung or network-mounted job directory. Cancellation or disconnect kills that request's isolated worker. A completed publication is not rolled back by a late cancellation.
- The adapter checks input digest and length, receipt's figure/units/rows/input digest, artifact size and digest, clean EOF **and** renderer exit before publishing. Files are staged and linked into fresh, never-overwritten names with read-only mode. The JSON receipt is published last. A crash can leave an unannounced staging file or artifact; **a lone file is not a successful publication**. Output persists under `mcp-<session>/`; opaque handles expire at disconnect. At most 64 artifacts and 128 MiB of artifact bytes per session. The owner manages disk quota/retention across sessions.
- `BYTE_IDENTITY_VERIFIED` is not structural, mathematical, engineering or visual approval. Trusted upstream job/revision/projection/solver provenance and appropriate human checks are separate. For structural checks, use the existing offline [Lab inspector](../../docs/dev/AGENT_ARTIFACTS.md) with independent expected identities. No arbitrary source, shell, file reads, asset previews, network, CAS, app session, authentication, or CAD writes are exposed.

## Test through MCP, rather than just the worker

```sh
MATHDRAW_TEST_BIN="$PWD/target/release/mathdraw" python3 -I -B scripts/tests/test_mathdraw_mcp.py -v
```

This drives actual MCP pipes for a controlled worker and the supplied native executable. Without the variable, the native cases run when the repository has a built debug binary; otherwise the native tests are explicitly skipped. Native coverage renders all four primitives to SVG and PDF, exercises an explicit 100,001-point dense render and invalid nodal values, independently hashes artifact bytes, parses SVG, and uses `pdfinfo` when installed. Mock controls include incompatible legacy capabilities, the 500,000-row dense input boundary, nodal row-aligned chunks, cancellation, stalls, stale/altered digests, wrong descriptors, incomplete/trailing bytes and failed worker exit.

For an independent client test and a repeatable control-plane size measurement, run
`python3 -B scripts/bench/mcp_figure.py --mathdraw "$PWD/target/release/mathdraw" --build-profile release`
in a development environment with the MCP Python client (tested with 1.29.0).
It renders a synthetic 20,000-row sine trace three times via genuine SDK sessions/calls
(one server session, new worker and file per render), rehashes every artifact,
and reports transport sizes and wall times. The example compact request-frame
size is reconstructed from the documented JSON, not an SDK wire capture. Byte
counts are not token counts. The benchmark is not part of the runtime install.
