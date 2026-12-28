#!/usr/bin/env python3
"""Measure real save-to-PDF latency and verify callback and recovery behaviour."""
from contextlib import contextmanager
from datetime import date
import hashlib
import os
from pathlib import Path
import shlex
import statistics
import subprocess
import sys
import tempfile
import time

from check_lab import CLI_PATH as CLI, LAB_ROOT, REPO_ROOT, wait_for_log
import mathdraw_lab as cli


def sha256_file(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()[:12]


def fmt_stats(vals):
    med = statistics.median(vals)
    return f"{med:.1f} ms (range {min(vals):.1f}–{max(vals):.1f} ms)"


def wait_for_file_change(path: Path, prev_sha: str, timeout_s: float = 20.0):
    t0 = time.perf_counter()
    while time.perf_counter() - t0 < timeout_s:
        if path.exists():
            cur = sha256_file(path)
            if cur != prev_sha:
                return (time.perf_counter() - t0) * 1000.0, cur
        time.sleep(0.02)
    raise TimeoutError(f"Timed out waiting for {path} to change from {prev_sha}")


def run_single_timed(src: Path, out: Path, sock: str, opt_level: str = "0"):
    env = os.environ.copy()
    env["MATHDRAW_SOCKET"] = sock
    t0 = time.perf_counter()
    subprocess.run(
        [sys.executable, str(CLI), str(src), "-o", str(out), "--opt-level", opt_level],
        env=env,
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return (time.perf_counter() - t0) * 1000.0


@contextmanager
def watcher(src, out, sock, *options):
    log = out.with_suffix(".log")
    cmd = [sys.executable, str(CLI), str(src), "-o", str(out), "--watch",
           "--poll-ms", "40", "--debounce-ms", "40", *options]
    with log.open("w") as stream:
        proc = subprocess.Popen(cmd, env=dict(os.environ, MATHDRAW_SOCKET=sock),
                                stdout=stream, stderr=stream)
        try:
            wait_for_log(proc, log, "[watch] published")
            yield proc, log
        finally:
            cli.stop_process(proc)


def wait_callbacks(path, count):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if path.exists() and len(path.read_text().splitlines()) >= count:
            if len(path.read_text().splitlines()) != count:
                raise AssertionError("Extra publication callback")
            return
        time.sleep(0.02)
    raise AssertionError(f"Missing callback {count}")


def small_plot(tmp, sock):
    helper = tmp / "WatchHelper2D.hs"
    main = tmp / "WatchSmall2D.hs"
    out = tmp / "small2d.pdf"
    log = tmp / "callbacks.txt"
    callback = tmp / "on_render.py"
    callback.write_text(f"import sys\nwith open({str(log)!r}, 'a') as f:\n    print(sys.argv[1], file=f)\n")

    def set_function(amp, freq):
        helper.write_text("module WatchHelper2D (waveFn) where\nwaveFn :: Double -> Double\n"
                          f"waveFn x = {amp} * sin ({freq} * x) * exp (-0.15 * x * x)\n")

    def set_title(title):
        main.write_text("import MathDraw.Lab\nimport WatchHelper2D\nfigure :: Figure\n"
                        f'figure = plot waveFn (-3,3) |> withAxes |> withGrid |> withTitle "{title}" |> render2d\n')

    set_function(1.0, 1.0)
    set_title("initial")
    times = []
    with watcher(main, out, sock, "--on-render", shlex.join([sys.executable, str(callback)])) as (proc, report):
        wait_callbacks(log, 1)
        digest = sha256_file(out)
        for k in range(1, 6):
            set_title(f"p={k}")
            elapsed, digest = wait_for_file_change(out, digest)
            times.append(elapsed)
            wait_callbacks(log, k+1)
        content = out.read_bytes()
        main.write_text("import MathDraw.Lab\nfigure = (\n")
        wait_for_log(proc, report, "[watch] build/render failed")
        if out.read_bytes() != content or len(log.read_text().splitlines()) != 6:
            raise AssertionError("Failed build replaced the PDF or invoked the hook")
        set_title("recovered")
        recovery, digest = wait_for_file_change(out, digest)
        wait_callbacks(log, 7)
        set_function(1.8, 2.1)
        helper_ms, _ = wait_for_file_change(out, digest)
        wait_callbacks(log, 8)
    cold = tmp / "ColdSmall2D.hs"
    cold.write_text(main.read_text())
    builds = [run_single_timed(cold, out, sock, opt) for opt in ("0","1")]
    params = []
    edits = []
    for k in range(1, 6):
        set_title(f"p={k}")
        params.append(run_single_timed(main, out, sock))
        set_function(1 + 0.05*k, 1.5)
        edits.append(run_single_timed(main, out, sock))
    return builds, times, recovery, helper_ms, params, edits


def dense_plot(tmp, sock):
    main_3d = tmp / "WatchDense3D.hs"
    out_3d = tmp / "dense3d.pdf"
    def write_3d(tube_r: float):
        main_3d.write_text(
            f"""import qualified MathDraw.Core as C
import MathDraw.Lab
figure :: Figure
figure = panelScope $ do
  let torus = torusSurface 1.40 0.54 (40, 24)
      tMat = (matteMaterial (C.Color 0.72 0.80 0.90 0.30)) {{ C.matTransparency = C.PerSheetGroup }}
      kMat = glossyMaterial (rgb 0.80 0.24 0.22)
      cam = cameraFrom (4.8, -4.4, 3.6) (0.0, 0.0, 0.0) 34.0
  crv <- torusKnotCurve 2 3 1.40 0.54 160
  let tube = closedSweep (circleProfile {tube_r:.3f} 16) crv
  sc <- scene3d [solid tMat (silhouetteOutline 0.4) torus, solid kMat (silhouetteOutline 0.5) tube]
  render3d (C.ViewSpec cam defaultLighting defaultRender Nothing) (C.Viewport 300.0 240.0) (pure sc)
""",
            encoding="utf-8",
        )

    write_3d(0.12)
    builds = [run_single_timed(main_3d, out_3d, sock, opt) for opt in ("0","1")]
    times = []
    with watcher(main_3d, out_3d, sock):
        digest = sha256_file(out_3d)
        for k in range(1, 6):
            write_3d(0.125 + 0.01*k)
            elapsed, digest = wait_for_file_change(out_3d, digest)
            times.append(elapsed)
    return builds, times


def main():
    with tempfile.TemporaryDirectory(prefix="mdlab_watch_") as tmp, cli.private_daemon(REPO_ROOT) as (sock, _):
        cold, small, recovery, helper_ms, params, edits = small_plot(Path(tmp), sock)
        builds, dense = dense_plot(Path(tmp), sock)
    ghc = subprocess.check_output(["ghc", "--numeric-version"], text=True).strip()
    rows = []
    for name, values in [("2D title",params), ("2D helper",edits), ("2D watch",small), ("3D watch",dense)]:
        series = ", ".join(f"{n:.1f}" for n in values)
        rows.append(f"| {name} | {fmt_stats(values)} | {series} |")
    report = f"""# Lab watch mode measurements

Measured on {date.today()} with GHC {ghc} and one persistent daemon.
Run `python3 -B lab/scripts/bench_watch.py` from the repository root.

The watcher uses `ghc -M` to track imported local modules. These measurements use
40 ms polling and 40 ms debounce. Watch times end at the first changed PDF.
The 2D check observed one callback per publication. A syntax error left the last
PDF intact and triggered no callback. Recovery took {recovery:.1f} ms and a
helper-only edit took {helper_ms:.1f} ms. The separate [Lab suite](../scripts/check_lab.py)
also exercises nested imports and paths with spaces.

| First run | `-O0` | `-O1` |
| --- | ---: | ---: |
| 2D plot | {cold[0]:.1f} ms | {cold[1]:.1f} ms |
| Torus and 160-segment knot | {builds[0]:.1f} ms | {builds[1]:.1f} ms |

| Warm run, `-O0` | Median and range | Five observations in ms |
| --- | --- | --- |
{chr(10).join(rows)}
"""
    (LAB_ROOT / "evidence" / "watch.md").write_text(report)
    print(f"Watch checks passed. Save-to-PDF medians {statistics.median(small):.1f} ms and {statistics.median(dense):.1f} ms.")


if __name__ == "__main__":
    main()
