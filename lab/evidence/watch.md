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
