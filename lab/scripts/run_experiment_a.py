#!/usr/bin/env python3
"""Run Experiment A: compare repeated negative control vs shared-draw vs local-ast."""
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

import mathdraw_lab as cli

REPO_ROOT = Path(__file__).resolve().parents[2]
LAB_ROOT = Path(__file__).resolve().parents[1]
PROXY_PATH = LAB_ROOT / "scripts" / "op_counter_proxy.py"


def build_experiment_a() -> Path:
    build_dir = LAB_ROOT / ".cache" / "experiment_a_build"
    build_dir.mkdir(parents=True, exist_ok=True)
    exe = build_dir / "experiment_a"
    t0 = time.perf_counter()
    cmd = [
        *cli.compiler(REPO_ROOT, LAB_ROOT), "--make", "-O0", "-Wall", "-Werror",
        "-package", "directory", "-i" + str(LAB_ROOT / "sandbox"), "-outputdir", str(build_dir),
        "-o", str(exe), str(LAB_ROOT / "sandbox/ExperimentA.hs"),
    ]
    subprocess.run(cmd, cwd=LAB_ROOT, check=True)
    compile_ms = (time.perf_counter() - t0) * 1000.0
    print(f"Built ExperimentA in {compile_ms:.1f} ms")
    return exe


def run_one(exe: Path, daemon_sock: Path, work: str, mode: str, tag: str, out_dir: Path):
    proxy_sock = Path(f"/tmp/mdlab-proxy-{work}-{mode}-{tag}-{os.getpid()}.sock")
    report_json = out_dir / f"ops_{work}_{mode}_{tag}.json"
    proxy = subprocess.Popen(
        [sys.executable, str(PROXY_PATH), "--listen", str(proxy_sock), "--upstream", str(daemon_sock), "--report", str(report_json)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.monotonic() + 5
        while not proxy_sock.exists():
            if proxy.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("The RPC counter did not start")
            time.sleep(0.02)
        pdf = out_dir / f"expA_{work}_{mode}_{tag}.pdf"
        svg = out_dir / f"expA_{work}_{mode}_{tag}.svg"
        env = dict(os.environ, MATHDRAW_SOCKET=str(proxy_sock), MATHDRAW_PROFILE="1")
        t0 = time.perf_counter()
        res = subprocess.run([str(exe), work, mode, str(pdf), str(svg)], env=env,
                             capture_output=True, text=True, check=True)
        wall_ms = (time.perf_counter() - t0) * 1000
    finally:
        cli.stop_process(proxy)
        proxy_sock.unlink(missing_ok=True)

    ops = json.loads(report_json.read_text(encoding="utf-8"))
    rt_us = sum(int(m) for m in re.findall(r"roundtrip_us=(\d+)", res.stderr))
    frame_bytes = sum(int(m) for m in re.findall(r"frame_bytes=(\d+)", res.stderr))
    root = ET.fromstring(svg.read_text(encoding="utf-8"))
    geom = sum(1 for el in root.iter() if el.tag.split("}")[-1] in ("path", "line", "polygon", "polyline", "rect", "circle"))
    svg_sha = hashlib.sha256(svg.read_bytes()).hexdigest()[:12]
    pdf_sha = hashlib.sha256(pdf.read_bytes()).hexdigest()[:12]
    return {
        "work": work,
        "mode": mode,
        "tag": tag,
        "wall_ms": round(wall_ms, 2),
        "client_roundtrip_ms": round(rt_us / 1000.0, 2),
        "client_frame_bytes": frame_bytes,
        "ops": ops,
        "svg_geom": geom,
        "svg_sha": svg_sha,
        "pdf_sha": pdf_sha,
    }


def main():
    exe = build_experiment_a()
    out_dir = LAB_ROOT / "out" / "experiment_a"
    out_dir.mkdir(parents=True, exist_ok=True)
    results = []
    for work in ("04", "05"):
        for mode in ("repeated", "shared-draw", "local-ast"):
            with cli.private_daemon(REPO_ROOT, subprocess.DEVNULL) as (sock, _):
                results.extend(run_one(exe, Path(sock), work, mode, tag, out_dir) for tag in ("cold", "warm"))

    summary_path = out_dir / "summary.json"
    summary_path.write_text(json.dumps(results, indent=2), encoding="utf-8")

    # Assertions required by Section 4.3
    by_key = {(r["work"], r["mode"], r["tag"]): r for r in results}
    for work in ("04", "05"):
        rep = by_key[(work, "repeated", "cold")]
        shd = by_key[(work, "shared-draw", "cold")]
        ast = by_key[(work, "local-ast", "cold")]
        assert shd["ops"].get("Split", 0) == 1, f"Work {work} shared-draw split != 1: {shd['ops']}"
        assert ast["ops"].get("Split", 0) == 1, f"Work {work} local-ast split != 1: {ast['ops']}"
        assert rep["ops"].get("Split", 0) > 1, f"Work {work} repeated split not > 1: {rep['ops']}"
        assert shd["svg_geom"] == ast["svg_geom"] == rep["svg_geom"], (
            f"Work {work} SVG geometry mismatch: {shd['svg_geom']} vs {ast['svg_geom']} vs {rep['svg_geom']}"
        )
        print(
            f"Work {work}: repeated Split={rep['ops'].get('Split')} ({rep['wall_ms']}ms cold), "
            f"shared-draw Split={shd['ops'].get('Split')} ({shd['wall_ms']}ms cold), "
            f"local-ast Split={ast['ops'].get('Split')} ({ast['wall_ms']}ms cold), "
            f"svg_geom={shd['svg_geom']} (identical across all 3)"
        )
    print("EXPERIMENT A PASSED.")


if __name__ == "__main__":
    main()
