# Figure stream 1: local binary data plane

`mathdraw figure-stream` is a foreground worker over its own stdin/stdout.
It is deliberately **not** a new operation of the trusted, session-based Unix
socket (Core RPC v15, four-byte frame length and serialized MessagePack).
No daemon, live CAD connection, shell, user-supplied path, font, script, CAS,
network listener, file write, Haskell compilation or credentials are needed.
It calls the project's actual Rust path, text and PDF/SVG exporters in process.
This operation is visualization, not mathematical proof or product approval.

## Windows x86_64 candidate build

The standalone worker cross-builds for native Windows x86_64 with Rust/Cargo
1.92.0 or later and the GNU MinGW toolchain (`x86_64-w64-mingw32-gcc`):

```sh
cargo build --locked --release --target x86_64-pc-windows-gnu --bin mathdraw
```

The resulting `target/x86_64-pc-windows-gnu/release/mathdraw.exe` exposes
`figure-stream` and `wrap-html` over ordinary process pipes. Clients must use
binary-mode pipes without LF or text translation; avoid `cmd.exe` or PowerShell
text redirection for raw chunks and artifacts. On Windows, `mathdraw --help`
lists only those two commands, while `mathdraw daemon` and `mathdraw --check`
exit with status 2 and report that they require a Unix runtime. This candidate
does not include the Unix-socket daemon, `--check`, the Haskell frontend, the
`mathdraw-cas-worker` executable or symbolic CAS path, the POSIX Python MCP
adapter, installer packaging or Linux release ABI checks. The Unix workspace
and release builds remain unchanged.

## Framing and control

Start one process per authority/owner. Use pipes in binary mode, never a PTY.
A control frame is a single UTF-8 JSON object terminated with LF, **including**
LF in the 8,192-byte limit. Unknown operations/fields, duplicate fields,
non-integer sizes and unsupported versions fail closed. No request ID is needed:
wait for each reply before sending another command. Only a chunk has a raw
request body, and only a successful finish has a raw response body. Body length
is exact, and there is **no separator after its last byte**. Do not read binary
data with a line reader; retain the same buffered reader throughout. There is
no partial or progressive image response. The size cap, request/reply
discipline and OS pipes provide transport backpressure;
this is not a multiplexed asynchronous job queue. Clients should also bound
worker lifetime, timeouts, outstanding output and number of concurrent workers.

| Request | Response (in addition to `ok:true`) |
| --- | --- |
| `{"op":"capabilities"}` | `protocol:"mathdraw.figure-stream"`, `version:1`, arrays `kinds`, `formats`, `encoding:"f64le"`, `limits`; optional `vertexScalar` and `densePolyline` extensions |
| `{"op":"begin","figure":{…}}` when idle | `rowBytes, expectedBytes, nextSeq:0` |
| `{"op":"chunk","seq":0,"bytes":M}` + LF + M raw bytes | `nextSeq,receivedBytes` after consuming, hashing and validating all complete rows in this chunk |
| `{"op":"finish"}` after all bytes | `mediaType,bytes,sha256,rows,inputSha256,figure` + LF + exactly `bytes` artifact bytes; worker is now idle |
| `{"op":"cancel"}` between chunks while active | `cancelled:true`; drops all partial state and returns to idle |

A malformed header, invalid chunk or failed render returns
`{"ok":false,"error":{"code":"…","message":"…"}}` with no artifact, then
terminates with status 2. Do **not** attempt stream resynchronization. EOF while
idle exits 0; EOF with an unfinished task is an error. If the worker is blocked
waiting for body bytes, writing an output, or inside the exporter, cancel by
terminating that dedicated process. There is no asynchronous in-frame cancel.
Discard partial responses, do not publish output until size and digest match;
temporary-file + atomic rename is a consumer responsibility.

## Figure descriptor and row layout

Example below describes three 2D samples; replace the digest with the lowercase
SHA-256 of their **concatenated binary rows** (not their JSON or CSV encoding).

```json
{"version":1,"kind":"polyline2d","format":"svg","sizePt":[432,240],
 "xRange":[0,2],"yRange":[-1,1],"xUnit":"s","yUnit":"V","rows":3,
 "sha256":"<64 lowercase hex digits>"}
```

All rows are packed IEEE-754 binary64 little-endian, without padding.
`format` is `svg` or `pdf`; media types are `image/svg+xml` and
`application/pdf`. All figure keys above are required (also for other kinds).
Both triangle kinds require `valueRange` and `valueUnit`; lines and segments
do not accept a value scale. Only `polyline2d` accepts the optional
[`profile`](#optional-dense-explicit-polyline-profile). Omit unused keys.

| kind | one row | semantics |
| --- | --- | --- |
| `polyline2d` | x,y (16 bytes) | Join consecutive samples in submitted order, across chunk boundaries. Minimum two rows. No sort, resampling, frequency assumption, interpolation of missing data, or arbitrary input domain generation. |
| `segments2d` | x0,y0,x1,y1 (32 bytes) | Each row is a separate segment. No join between adjacent rows. Use this for intentional gaps, never NaN delimiters. |
| `triangles2d-scalar` | x0,y0,x1,y1,x2,y2,value (56 bytes) | Each nondegenerate projected triangle has a **cell-associated constant scalar**, not three nodal values. Rows paint in input order, later over earlier. No triangulation, smoothing or inferred physical values in holes. |
| `triangles2d-vertex-scalar` | x0,y0,v0,x1,y1,v1,x2,y2,v2 (72 bytes) | A scalar at each vertex. Linear interpolation within each supplied triangle, displayed in 16 discrete bands. See [nodal limits and boundary rules](#optional-point-associated-scalar-triangles). |

Use one kind per figure. For a waveform, supply the actual sample positions
and units. Separate series or gaps must not be silently connected.
For a planar scalar field, preserve the original association: do not replace
three node values by one face mean. Neither triangle kind extrapolates
across holes.
Solving the field, choosing a physical plane and presenting an interactive
3D or time-dependent view are outside this interface.

The intervals `xRange, yRange, valueRange` are closed two-number arrays with
finite, strictly increasing endpoints and finite difference. Every value must
be finite and inside its declared interval. Constant data still needs an explicit
nonzero display span; no implicit padding/clamping/log scale. Units are literal
labels: 1–24 UTF-8 bytes of ASCII alphanumerics or `/.*^()%_-µΩ°·²³−`; use
`1` for dimensionless. There is no automatic unit conversion. The returned descriptor preserves the exact range endpoints.
The page shows a boxed grid with numeric 1/2/5 major ticks, x to the right and
y upwards, with labels outside the data rectangle. When numbers are large,
small or extremely close, the axis caption explicitly gives the multiplier
and/or offset needed to read the ticks. These change only the printed scale,
never the binary64 input coordinates. No unbounded tick iteration occurs.

Page size is in PostScript points (72/in), width 144–4096, height 96–4096.
The page reserves 48 pt on the left, 16 on the right and 34 at the bottom.
The top margin is 23 pt for lines, 42 for constant cells and 60 for nodal
fields. Nodal plots may add margins to preserve equal aspect. Axis captions,
numeric ticks and the scalar key occupy separate bands. Cell colors
interpolate the encoded sRGB channels from
(0.10,0.20,0.40) to (0.85,0.92,0.68). All three channels and thus luminance
increase from low to high; the key reads left to right. No perceptual
uniformity or calibrated physical intensity is implied.
This publication graphic is not a numeric interchange format: use original
rows for quantitative work. Native presentation geometry, font outlines,
output precision and color quantization apply even though samples are not
decimated.

## Bounds, provenance and failure handling

The default limits in the `limits` object are `maxControlBytes:8192`, `maxChunkBytes:262144`,
`maxInputBytes:4194304`, `maxRows:100000`, `maxOutputBytes:16777216`,
`maxInFlight:1`. Segment/cell figures need at least one row. Chunks must be
nonempty, a whole number of rows, contiguous (seq starts at 0, increment by 1),
and cannot exceed the remaining declared bytes. Round chunk capacity down
to a multiple of rowBytes. Multiple figures may reuse an idle worker; no cache
or cross-owner data handles are exposed. Only one transport chunk is allocated
at a time. **Renderer memory is not constant** in the dataset: native paths,
scene and whole encoded output are materialized, and the output limit is
checked after export. Limits are not an RSS or hard wall-clock guarantee.

Compare `inputSha256` with the caller's pinned dataset and compare the
returned `figure` with the submitted descriptor (JSON values, not lexical
key order). Verify the output `bytes` and `sha256` independently. SHA-256 is
an integrity check, not authorization, a solver result or a signed certificate.
Pin independent solver/job/revision/projection hashes upstream and retain them
alongside the receipt; the worker cannot attest to a file it never read.
A CSV wrapper hashes the converted binary64 rows, not the original CSV bytes.

Representative codes: `CONTROL_FRAME,CONTROL_SCHEMA,VERSION,SIZE,RANGE,UNIT,PROFILE,NODE_CONFLICT,
VALUE_SCALE,DIGEST,BUDGET,BUSY,NO_TASK,SEQUENCE,CHUNK_SIZE,TRUNCATED_CHUNK,
NONFINITE,OUT_OF_RANGE,DEGENERATE,INCOMPLETE,HASH_MISMATCH,TRUNCATED_TASK,
OUTPUT_BUDGET,LABEL,EXPORT,IO`. Use the code for decisions, not the English
message. The protocol does not promise byte-identical output across renderer
versions, platforms, or exporter changes.

## Optional point-associated scalar triangles

Discover `triangles2d-vertex-scalar` in `kinds` and the `vertexScalar`
capability object before using this extension. Its `bands:16`, `maxRows:16384`,
`maxPolygons:131072`, `minSizePt:[240,144]`, and
`equalAspectForSameUnits:true` are independent of the original cell-constant
primitive. The figure kind is `triangles2d-vertex-scalar`; all other descriptor
keys match the constant-cell kind (including the mandatory, increasing,
finite `valueRange` and explicit `valueUnit`). Each 72-byte f64-le row is

```text
x0,y0,value0, x1,y1,value1, x2,y2,value2
```

Each triangle represents a scalar field linear in its barycentric coordinates.
For the declared bounds `a=valueRange[0], b=valueRange[1]`, normalize every
vertex's original scalar to `t=(value-a)/(b-a)`. The displayed field is the
**16-band quantized visualization** of that interpolant, not a cell mean, a
smooth color interpolation, a recovered higher-order shape function or a
recomputed physical field. Band i covers
`a+(b-a)*i/16 <= value < a+(b-a)*(i+1)/16`; the final band also includes b.
These are mathematical interval definitions, evaluated in binary64 normalized
coordinates. Each band has the monotone palette color evaluated at its interval
midpoint; the top legend shows 16 equal-width swatches, the declared color scale and its unit (not the observed extrema),
and the boundary convention. A constant plateau exactly on a band boundary is
assigned to the upper band (except b, which belongs to the last band).

The [eight-triangle CSV example](../../examples/figure-stream/window-field.csv)
and its [rendered page](../assets/figure-stream-window.svg) show both the
bands and an unmeshed hole. Run the example in the [quickstart](../manual/en/QUICKSTART.md#plot-a-field-with-a-hole).

Compute each crossing directly on the original triangle edge in canonical
scalar order. This gives bit-identical crossings for an exactly shared edge,
regardless of face winding or chunk boundary. Adjacent positive-area bands
share their closed geometric boundary; its measure is zero, and the upper
band is painted later within a face. Standard PDF/SVG coordinate precision
and viewer antialiasing apply at boundaries; the graphic is not an exact
point-query interchange format. Tiny projected shapes below native display
resolution may not be distinguishable. No triangles are generated outside
the submitted domain. Repeated exact input x/y pairs must have the same
original scalar (signed zero canonicalized), or the request fails with
`NODE_CONFLICT`. Zero projected area fails with `DEGENERATE`. This is a
planar publication renderer, not a geometric mesh validator: no verification
of overlap, global orientation, conformity, disconnected region identities,
or suitability of a 3D projection. Later supplied faces paint over earlier
ones. Supply only the intended coplanar surface, never project multiple
depths onto the same figure or use a rendered band as an engineering proof.

For the same literal x and y unit, the plot is centered within its assigned
margins and preserves equal physical scale. Incompatible unequal unit labels
keep independent coordinate scales. This does not infer unit conversion.
An excessively narrow equal-aspect rectangle (under 64 pt wide or 34 pt high)
fails with `SIZE`; pad the declared view interval transparently or enlarge the
page. The top margin is 60 pt for the swatches and captions. Constant data
needs a nonzero display span supplied explicitly; retain actual observed
bounds separately.

The unchanged 256 KiB aligned chunk ceiling, 4 MiB input budget and 16 MiB
artifact limit remain in force along with the narrower nodal row and generated
polygon ceilings. A single input triangle may cross all 16 bands; if cumulative
generated positive-area polygons exceed 131,072, reject midstream with
`BUDGET`. Do not omit any triangles to fit. The extra geometry is materialized
by the native render path; these are admission/output limits, not a fixed RSS
or a guaranteed publication time.

## Optional dense explicit polyline profile

A client that has more than 100,000 actual samples may discover
`densePolyline:{profile:"dense-polyline-v1",maxRows:500000,maxInputBytes:8388608}`.
It may then opt in by adding `"profile":"dense-polyline-v1"` to the figure
descriptor. Only `polyline2d` permits this field. It is echoed by finish
and must be verified like all other descriptor fields. The original default
100,000-row/4 MiB limits remain unchanged if profile is absent. A dense
polyline can contain at most 500,000 original binary64 x/y pairs (8,000,000
bytes, still below the separate 8 MiB input ceiling). Chunks and output
remain limited to 256 KiB and 16 MiB respectively; renderer memory grows
with the number of points. This is an explicit bounded profile, not a
license to increase arbitrary input limits. Unsupported or oversized data
must be refused, never silently sampled, truncated, concatenated or reduced.
