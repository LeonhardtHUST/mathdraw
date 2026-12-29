# Positioned Glyphs & Formula Backend Verification

Sources: [Formula.hs](../src/MathDraw/Lab/Formula.hs), [FormulaProof.hs](../scripts/FormulaProof.hs), [formula_bridge.py](../scripts/formula_bridge.py), and [check_formula_backends.py](../scripts/check_formula_backends.py). Client and daemon must run the same protocol version. The `rtex` subprocess, Display List, and event cache live strictly inside Lab.

## Reproduction

```sh
cargo build --release --locked -p mathdraw-daemon
export MATHDRAW_DAEMON="$PWD/target/release/mathdraw-daemon"
python3 -B lab/scripts/check_formula_backends.py --replay
python3 -B lab/scripts/check_formula_backends.py --live
```

Both commands require GHC, Cabal, Python, `msgpack`, `fontTools`, `qpdf`, Poppler, and real STIX font files. `--replay` reads [stix-page.json](../scripts/formula/stix-page.json) (recorded from [reference.tex](../scripts/formula/reference.tex); contains layout numbers and font references only, no font bytes) without invoking a typesetting engine. `--live` additionally requires Pillow, `latex`, `dvisvgm`, `typst`, `kpsewhich`, `lualatex`, `unicode-math`, `fontspec`, and local `rtex`. Outputs go to `target/text-audit/positioned/`.

Verified environment: `rtex 0.0.5` (binary SHA-256 `a32de25533e121ee66439dfc281d96ce98747989df1a89ae7615cf73cc4934f2`), `LuaHBTeX 1.24.0`, and STIX Two 2.12 (`OS/2 v4`, `fsType = 0`) from TeX Live `fonts/opentype/public/stix2-otf` (recorded in `stix.json` and [live.py](../scripts/formula/live.py)). Strict font-permission policy is preserved.

## Outputs & Findings

Manual copy-paste testing confirms that copying `rtex` formulas from PDF currently yields garbled text because positioned glyphs lack reliable Unicode mappings; this is tracked separately from visual embedding in the [Roadmap](../../docs/dev/ROADMAP.md#1-publication-color--cross-viewer-verification).

- For positioning comparisons and the six typography experiments, see [Typography & Glyph Geometry](text-studies.md).
- Three-backend comparison generates `backends.pdf` and `backends.svg` for `\frac{x_i^2}{\sqrt{1+x}}` (Typst: `$frac(x_i^2, sqrt(1+x))$`). LaTeX and Typst return outlines only (ink sizes 28.200 × 22.429 bp and 20.840 × 17.660 bp, unknown baseline); `rtex` reports logical width 21.631893 bp, height 12.692880 bp, depth 7.226410 bp.
- `rtex` comparison generates `rtex.pdf`, `rtex-outlines.pdf`, and `rtex.svg` (4 glyph runs + 2 rules; 7 glyphs share a 1,072-byte CFF subset; all 7 counted as `pdfUnmappedGlyphs`, while page titles remain searchable plain text).
- Whole-page fallback uses `x\pdfextension literal direct {q Q}+y` (`whole-reference.pdf` → `whole.pdf`), re-importing via `pdfDocOpen` / `pdfDocPage 1` once without double-stamping preview glyphs; unsupported images, arbitrary XObjects, clips, or unverified graphics state are explicitly rejected.

## Automated Acceptance Matrix

| Item | Entry Point & Measured Result |
| --- | --- |
| G01, G02 | Cargo `positioned_round_trip_does_not_shape_or_reapply_offsets`: native `AV To` round-trip preserves outlines/metrics, shifts glyph 2 up by 3 bp without disturbing other origins or invoking the shaper. |
| G03 | `scripts/audits/check_text_exports.py`: compares `Tm`, SVG origins, curves, and billboards across rotation, reflection, shear, and non-uniform scaling (`< 0.01 bp` error). |
| G04, G05 | `text.rs`, `TextSpec.hs`, `contracts.py`: whitespace, empty lists, GID 0, unmapped glyphs, combining marks, invalid face/GID/ranges, limits, and non-finite coordinates fail cleanly without poisoning subsequent requests. |
| G06 | `aliases.pdf`: `ffi`, `ﬃ`, and unmapped homoglyphs share one underlying font stream; RTL logical source matches both Poppler outputs strictly, including non-BMP characters. |
| G07, G08 | `TextProof.hs`, `positions.py`, `lifecycle.py`: repeated Forms, variation-axis isolation, all three `PdfTextMode` policies, batch import, expired leases, file replacement, and cross-session rejection. |
| F01 | Both direct and IO-separated APIs verified; TeX errors surface as `FormulaError` and Core failures propagate via `DrawError`. |
| F02 | `6578176 sp = 100 bp`. LuaLaTeX box dimensions match Display List (`1422984`, `834960`, `475366 sp`); max error vs. source PDF for font size, GID, position, and rules is `0.000477 bp` (limit `0.01 bp`). `collection.tex` verifies TTC faces (`subfont 1, 2` → `face 0, 1`). |
| F03 | Fractions, radicals, sub/superscripts, and stretchy delimiters all pass through the positioned path (`delimiters.pdf` mixes math and text fonts). |
| F04 | `interleaved.pdf` preserves glyph / translucent bar / glyph paint order across layers. Unknown commands trigger whole-page fallback; after fixing the `usvg 0.45` transform bug, `whole.pdf` vs. reference at 720 dpi has mean absolute gray diff `9.11 / 255` (threshold `14`). |
| F05 | 30 live content edits in one process (`start`/`end` in UTF-8 bytes) all hit `fast` routing and `ParagraphUpdate`; duplicate inputs hit cache; stale/delete replay passes; preview v31 matches converged layout. |
| F06 | Recovery after syntax error, CJK offsets, preamble update, killed subprocess recovery, and empty-queue timeout all verified (logged in `bridge.jsonl`). |
| F07 | Cold, changed-content, repeated, and whole-page fallback timings recorded below. |

Root cause of the generic PDF-import distortion: `usvg 0.45` applied cached absolute transforms twice (`0.00996264` squared to `0.00009925419`, also canceling the Y-axis flip). Accumulating local matrices down the node tree aligned referenced glyphs with direct paths; imported PDF pages preserve physical page margins while plain SVGs keep ink bounds.

## Timings

End-to-end latency from submission to PDF write (ms; 1 cold run, 5 runs for changed/repeated reported as `median / nearest-rank P95`):

| Backend | Cold | Changed Content | Repeated Input |
| --- | ---: | ---: | ---: |
| LaTeX | 567.04 | 448.16 / 458.72 | 2.23 / 2.32 |
| Typst | 12.91 | 12.99 / 13.89 | 2.30 / 3.19 |
| `rtex` full layout | 2895.53 | 1703.26 / 1951.30 | 4.83 / 6.43 |

Across 30 incremental previews: edit-to-event `0.842 / 1.606 ms`, conversion `4.378 / 7.274 ms`, client draw & write `4.242 / 9.405 ms`, end-to-end **9.763 / 16.485 ms**. Final background convergence ~`1473.50 ms`. Whole-page fallback: layout ~`1568 ms`, reference rebuild & conversion ~`1792 ms`.

Evidence artifacts (`events.jsonl`, `edits.json`, `bridge.jsonl`, `live.report`, `live.daemon.log`, `measurements.json`, `reference.json`, `lua.objects.json`, `rtex.objects.json`, `*.raw.txt`) time events, `Draw`, and disk writes separately. `SimpleRenderer` is retained for single-asset backends and `FormulaRenderer` for stateful multi-run backends; ordered layers express all observed paint orders without needing a new Core composite-asset primitive.
