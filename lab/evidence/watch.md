# Lab watch mode measurements

Measured on 2026-12-29 with GHC 9.6.7 and one persistent daemon.
Run `python3 -B lab/scripts/bench_watch.py` from the repository root.

The watcher uses `ghc -M` to track imported local modules. These measurements use
40 ms polling and 40 ms debounce. Watch times end at the first changed PDF.
The 2D check observed one callback per publication. A syntax error left the last
PDF intact and triggered no callback. Recovery took 1413.4 ms and a
helper-only edit took 1250.2 ms. The separate [Lab suite](../scripts/check_lab.py)
also exercises nested imports and paths with spaces.

| First run | `-O0` | `-O1` |
| --- | ---: | ---: |
| 2D plot | 1108.4 ms | 1179.6 ms |
| Torus and 160-segment knot | 1286.6 ms | 1329.4 ms |

| Warm run, `-O0` | Median and range | Five observations in ms |
| --- | --- | --- |
| 2D title | 1149.3 ms (range 1087.2–1163.7 ms) | 1124.2, 1149.3, 1087.2, 1163.7, 1155.6 |
| 2D helper | 1205.5 ms (range 1110.8–1356.3 ms) | 1205.5, 1279.9, 1110.8, 1356.3, 1169.3 |
| 2D watch | 1309.9 ms (range 1290.7–1330.3 ms) | 1330.3, 1290.7, 1311.5, 1291.5, 1309.9 |
| 3D watch | 1559.5 ms (range 1486.0–1686.5 ms) | 1686.5, 1559.5, 1487.2, 1486.0, 1570.0 |

## Phase breakdown & persistent GHCi reload (2026-12-30, GHC 9.0.2)

Measured against one persistent release `mathdraw-daemon` on the same 2D and 3D
figures used by `bench_watch.py` (excluding `--watch` polling/debounce).

Current `mathdraw-lab --watch` path (`ghc -M` + `ghc --make -O0` + `driver`):

| Phase (2D plot) | Cold run | Warm edits (3 runs) |
| --- | ---: | ---: |
| `ghc -M` (local dependencies) | 1142.3 ms | 161.3–174.9 ms |
| `ghc --make -O0` + link | 1189.8 ms | 619.3–690.1 ms |
| Launch `driver` + daemon render | 55.1 ms | 6.7–7.5 ms |
| **Total** | **2389.5 ms** | **789.3–873.4 ms** |

Persistent GHCi session (`:r` + `runFigure`, the core loop used by `ghcid`):
cold startup + load + first 2D render took 376.6 ms; first 3D render took 163.4 ms.

| Warm run, persistent GHCi | `:reload` | `runFigure` | Total median | Range (ms) |
| --- | ---: | ---: | ---: | ---: |
| 2D title edit (5 runs) | 4.1–8.8 ms | 6.9–9.7 ms | **15.6 ms** | 11.0–16.1 |
| 2D helper-only edit (3 runs) | 2.9–3.7 ms | 5.8–7.9 ms | **9.6 ms** | 9.2–11.3 |
| 3D torus + 160-segment knot (5 runs) | 10.5–14.1 ms | 140.3–142.7 ms | **153.8 ms** | 151.4–155.0 |

Note: `ghcid` itself was not installed in the offline measurement environment;
these figures measure the underlying persistent GHCi `:r` + `runFigure` loop
directly. Driving single-shot `mathdraw-lab` from an external watcher still
incurs the `ghc --make` rebuild cost above.
