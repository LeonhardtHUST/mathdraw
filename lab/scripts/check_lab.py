#!/usr/bin/env python3
"""Unified verification harness for MathDraw Lab (--smoke, --all, --bench)."""
import argparse
import hashlib
import math
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path
from unittest.mock import patch

import mathdraw_lab as cli

REPO_ROOT = Path(__file__).resolve().parents[2]
LAB_ROOT = Path(__file__).resolve().parents[1]
CLI_PATH = LAB_ROOT / "scripts" / "mathdraw-lab"


def module_sets():
    library = (LAB_ROOT / "mathdraw-lab.cabal").read_text().split("\nlibrary\n", 1)[1].split("\ntest-suite", 1)[0]
    visible, hidden = library.split("exposed-modules:", 1)[1].split("other-modules:", 1)
    return set(visible.split()), set(hidden.split("build-depends:", 1)[0].split())


def check_public_api():
    public, internal = module_sets()
    root = LAB_ROOT / "src"
    files = {".".join(p.relative_to(root).with_suffix("").parts): p for p in root.rglob("*.hs")}
    hidden = {m for m in files if ".Internal." in m}
    if internal != hidden or public != files.keys() - hidden:
        raise AssertionError("Cabal library and Lab source module sets differ")
    entry = files["MathDraw.Lab"].read_text()
    exported = set(re.findall(r"\bmodule (MathDraw\.Lab\.\w+)", entry))
    if exported != public - {"MathDraw.Lab", "MathDraw.Lab.Formula", "MathDraw.Lab.Runner", "MathDraw.Lab.Picture"}:
        raise AssertionError("Unexpected Lab umbrella module list")
    api = (LAB_ROOT / "API_REFERENCE.md").read_text()
    headings = set(re.findall(r"^## \d+\. `(MathDraw\.Lab\.\w+)`", api, re.M))
    if headings != public - {"MathDraw.Lab"}:
        raise AssertionError(f"Module reference headings differ: {headings ^ (public - {'MathDraw.Lab'})}")
    for module in sorted(headings):
        header = files[module].read_text().split(") where", 1)[0].split("module " + module, 1)[1]
        names = set(re.findall(r"\b[A-Za-z][A-Za-z0-9_]+\b", re.sub(r"--[^\n]*", "", header)))
        section = api.split("`" + module + "` —", 1)[1].split("\n## ", 1)[0]
        documented = set(re.findall(r"[A-Za-z][A-Za-z0-9_]+", section))
        if names - documented:
            raise AssertionError(f"Undocumented exports in {module}: {sorted(names - documented)}")
    print(f"  PASS: {len(public)} public modules, {len(exported)} re-exports and {len(internal)} internal modules")


def check_package_visibility(ghc, tmp_dir):
    public, _ = module_sets()
    probe = tmp_dir / "Visibility.hs"
    probe.write_text("module Visibility where\n" + "".join(f"import {m} ()\n" for m in sorted(public)))
    command = [*ghc, "-i", "-fno-code", str(probe)]
    subprocess.run(command, cwd=LAB_ROOT, check=True)
    probe.write_text("module Visibility where\nimport MathDraw.Lab.Internal.Grid ()\n")
    result = subprocess.run(command, cwd=LAB_ROOT, capture_output=True, text=True)
    if not result.returncode or "hidden module" not in result.stderr:
        raise AssertionError(f"Expected the internal module to be hidden: {result.stderr}")
    print("  PASS: every public module imports, internal grid module is hidden")


def check_manual_examples(ghc, tmp_dir):
    manual = (LAB_ROOT / "API_REFERENCE.md").read_text()
    code = re.findall(r"^```haskell\n(.*?)^```$", manual, re.M | re.S)
    if not code:
        raise AssertionError("Expected Haskell code in the API reference")
    source = tmp_dir / "Manual.hs"
    source.write_text("module Manual where\n" + "\n".join(code))
    subprocess.run([*ghc, "-i", "-fno-code", str(source)], cwd=LAB_ROOT, check=True)
    print(f"  PASS: typechecked {len(code)} code blocks from the API reference")


def check_static_hygiene():
    print("[Static] Checking import hygiene, Internal hiding, English comments, complexity & root isolation...")
    plain_re = re.compile(r"\bMathDraw\.Plain\b")
    # Display text may use any script. Skip string literals, even those containing "--".
    tokens = re.compile(r'"(?:\\.|[^"\\])*"|(?P<comment>--[^\n]*|\{-[\s\S]*?-\})')
    cjk_re = re.compile(r"[\u3400-\u9fff]")
    for p in sorted(LAB_ROOT.rglob("*.hs")):
        if any(part in p.parts for part in (".cache", ".ghc-pkg-db", "out", "dist-newstyle")):
            continue
        text = p.read_text(encoding="utf-8")
        if plain_re.search(text):
            raise AssertionError(f"Forbidden MathDraw.Plain import/reference in {p}")
        if any(cjk_re.search(m["comment"] or "") for m in tokens.finditer(text)):
            raise AssertionError(f"Non-English CJK text found in a comment in {p}")

    check_public_api()

    # Check root cabal.project has no lab reference
    root_proj = REPO_ROOT / "cabal.project"
    if root_proj.exists():
        proj_txt = root_proj.read_text(encoding="utf-8")
        if re.search(r"\blab\b", proj_txt):
            raise AssertionError("Root cabal.project must not reference lab/")

    for p in sorted((LAB_ROOT / "src").rglob("*.hs")):
        check_function_lengths(p)
    print("  PASS: 0 MathDraw.Plain, Internal hidden, English comments, all src functions <= 100L, root cabal.project clean.")


def check_function_lengths(p):
    lines = p.read_text(encoding="utf-8").splitlines()
    cur_fn = None
    cur_start = 0
    for idx, line in enumerate(lines, 1):
        # A signature can start on the line following the function name.
        next_line = lines[idx] if idx < len(lines) else ""
        if re.match(r"^[a-z][A-Za-z0-9_']*\s*::", line + "\n" + next_line):
            if cur_fn and (idx - cur_start) > 100:
                raise AssertionError(f"Function {cur_fn} in {p.name} exceeds 100 lines ({idx - cur_start}L)")
            cur_fn = line.split("::")[0].strip()
            cur_start = idx
    if cur_fn and (len(lines) - cur_start + 1) > 100:
        raise AssertionError(f"Function {cur_fn} in {p.name} exceeds 100 lines ({len(lines) - cur_start + 1}L)")


def expected_checks():
    tests = LAB_ROOT / "test"
    main = (tests / "LabSpec.hs").read_text()
    regression = (tests / "Regressions.hs").read_text()
    numerics = (tests / "NumericalContracts.hs").read_text()
    names = re.findall(r'\b(?:assertTrue|assertEq)\s+"([^"]+)"', main)
    names += re.findall(r'"  \[PASS\] ([^"]+)"', main)
    names += re.findall(r'\b(?:check|ioCheck)\s+"([^"]+)"', regression)
    names += re.findall(r'\bexpect\s+"([^"]+)"', numerics)
    if not names or len(set(names)) != len(names):
        raise AssertionError("LabSpec check names must be nonempty and unique")
    return set(names)


def run_labspec(sock_path: Path, tmp_dir: Path) -> int:
    print("[Tests] Running LabSpec unit & live-daemon suite...")
    env = dict(os.environ, MATHDRAW_SOCKET=str(sock_path))
    env["MATHDRAW_LAB_ARTIFACTS"] = str(tmp_dir)
    binary = REPO_ROOT / "target/release/mathdraw"
    if binary.is_file():
        env.setdefault("MATHDRAW_BIN", str(binary))
    expected = expected_checks()
    if shutil.which("cabal"):
        cmd = ["cabal", "test", "lab-test", "--test-show-details=direct"]
    else:
        db_dir = cli.ensure_ghc_pkg_db(REPO_ROOT, LAB_ROOT)
        test_dir = LAB_ROOT / ".cache" / "labspec_build"
        test_dir.mkdir(parents=True, exist_ok=True)
        exe = test_dir / "labspec"
        subprocess.run([
            "ghc", "--make", "-threaded", "-O0", "-Wall", "-Werror", "-package-db", str(db_dir / "package.db"),
            "-package", "mathdraw", "-isrc", "-itest", "-idemos", "-outputdir", str(test_dir), "-o", str(exe), "test/LabSpec.hs",
        ], cwd=LAB_ROOT, check=True)
        cmd = [str(exe)]
    res = subprocess.run(cmd, cwd=LAB_ROOT, env=env, capture_output=True, text=True)
    out = res.stdout + res.stderr
    actual = Counter(re.findall(r"^\s*\[PASS\] (.*)$", out, re.M))
    missing = expected - actual.keys()
    extra = actual.keys() - expected
    repeated = [name for name, count in actual.items() if count != 1]
    if res.returncode or missing or extra or repeated or "ALL LABSPEC TESTS PASSED." not in out:
        raise AssertionError(f"LabSpec {missing=} {extra=} {repeated=}\n{out}")
    print(f"  PASS: LabSpec ran all {len(expected)} distinct checks exactly once.")
    return len(actual)


def check_region_ink(folder: Path):
    """Compare the final stroked pixels with the exact support of regionProbe."""
    from io import BytesIO
    from PIL import Image, ImageChops, ImageDraw, ImageFilter

    scale = 8
    size = (248 * scale, 156 * scale)
    expected = Image.new("L", size)
    draw = ImageDraw.Draw(expected)

    def rect(x, y, right, top, ink=255):
        draw.rectangle(((x+14)*scale, (142-top)*scale, (right+14)*scale-1, (142-y)*scale-1), fill=ink)

    # Union, intersection, difference and the two disjoint XOR components.
    for left, right in [(5,45), (73,85), (113,127), (167,181), (193,207)]:
        rect(left,80,right,120)
    rect(6,6,94,66)
    rect(18,18,82,54,0)
    rect(34,28,66,44)
    rect(106,8,138,60)
    rect(174,8,206,60)
    rect(138,33,174,35)

    # Exclude one antialiased edge pixel and the page frame.
    interior = expected.filter(ImageFilter.MinFilter(3))
    support = expected.filter(ImageFilter.MaxFilter(3))
    viewport = (15 * scale, 15 * scale, 233 * scale, 141 * scale)
    raster = folder / "regions"
    subprocess.run(["pdftoppm", "-r", str(72*scale), "-singlefile", raster.with_suffix(".pdf"), raster], check=True)
    svg = subprocess.check_output(["rsvg-convert", "-w", str(size[0]), raster.with_suffix(".svg")])
    for fmt, source in [("PDF", raster.with_suffix(".ppm")), ("SVG", BytesIO(svg))]:
        with Image.open(source) as image:
            if image.size != size:
                raise AssertionError(f"{fmt} region fixture size {image.size} differs from {size}")
            ink = image.convert("L").point(lambda p: 255 if p < 160 else 0)
        missing = ImageChops.subtract(interior, ink).getbbox()
        escaped = ImageChops.subtract(ink, support).crop(viewport).getbbox()
        if missing or escaped:
            raise AssertionError(f"{fmt} region ink {missing=} {escaped=}")
    print("  PASS: PDF and SVG preserve all Boolean regions, holes, the island and the 2 pt bridge.")


def verify_pdf_svg(pdf_path: Path, svg_path: Path, label: str):
    if not pdf_path.exists() or pdf_path.stat().st_size < 1000:
        raise AssertionError(f"{label}: PDF missing or too small: {pdf_path}")
    if not svg_path.exists() or svg_path.stat().st_size < 500:
        raise AssertionError(f"{label}: SVG missing or too small: {svg_path}")
    info = subprocess.check_output(["pdfinfo", str(pdf_path)], text=True)
    pages_m = re.search(r"Pages:\s+(\d+)", info)
    size_m = re.search(r"Page size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts", info)
    if not pages_m or int(pages_m.group(1)) != 1:
        raise AssertionError(f"{label}: expected 1 PDF page, got:\n{info}")
    w_pt, h_pt = float(size_m.group(1)), float(size_m.group(2))
    if not (math.isfinite(w_pt) and math.isfinite(h_pt) and w_pt > 10 and h_pt > 10):
        raise AssertionError(f"{label}: invalid PDF page size {w_pt}x{h_pt}")

    svg_txt = svg_path.read_text(encoding="utf-8")
    if re.search(r"\b(NaN|Infinity|-Infinity)\b", svg_txt):
        raise AssertionError(f"{label}: non-finite coordinate token in SVG!")
    root = ET.fromstring(svg_txt)
    if not root.tag.endswith("svg"):
        raise AssertionError(f"{label}: SVG root element is {root.tag}, expected svg")
    vb = root.attrib.get("viewBox", "")
    vb_parts = [float(x) for x in vb.split()] if vb else []
    if len(vb_parts) != 4 or not all(math.isfinite(x) for x in vb_parts) or vb_parts[2] <= 0 or vb_parts[3] <= 0:
        raise AssertionError(f"{label}: invalid SVG viewBox '{vb}'")
    ids = {el.attrib["id"] for el in root.iter() if "id" in el.attrib}
    for ref in re.findall(r"url\(#([^)]+)\)", svg_txt):
        if ref not in ids:
            raise AssertionError(f"{label}: dangling SVG ref url(#{ref})")
    geom = sum(1 for el in root.iter() if el.tag.split("}")[-1] in ("path", "line", "polygon", "polyline", "rect", "circle"))
    if geom < 5:
        raise AssertionError(f"{label}: SVG geometry too sparse ({geom})")
    sha = hashlib.sha256(pdf_path.read_bytes()).hexdigest()[:12]
    print(f"  PASS {label:28s}: PDF 1p {w_pt:5.0f}x{h_pt:<4.0f}pt sha={sha} | SVG geom={geom}")
    return {"pages": 1, "w": w_pt, "h": h_pt, "sha": sha, "viewBox": vb, "geom": geom}


def run_cli_figure(sock_path: Path, hs_path: Path, out_pdf: Path, target: str = "figure"):
    env = os.environ.copy()
    env["MATHDRAW_SOCKET"] = str(sock_path)
    cmd = [sys.executable, str(CLI_PATH), str(hs_path), "--target", target, "-o", str(out_pdf), "--both"]
    subprocess.run(cmd, env=env, check=True)


def run_negative_cli_tests(sock_path: Path, tmp_dir: Path):
    print("[Negatives] Running CLI & runtime negative tests (bad target, bad format, bad socket, preserve-on-error)...")
    env = os.environ.copy()
    env["MATHDRAW_SOCKET"] = str(sock_path)

    # 1. Invalid sigma preserves existing PDF
    sentinel = tmp_dir / "sentinel.pdf"
    sentinel.write_bytes(b"%PDF-1.4 SENTINEL\n")
    res = subprocess.run(
        [sys.executable, str(CLI_PATH), str(LAB_ROOT / "demos" / "MultiPanelGaussian.hs"),
         "--target", "invalidSigma", "-o", str(sentinel)],
        env=env, capture_output=True, text=True,
    )
    if res.returncode == 0 or "INVALID_SIGMA" not in res.stderr:
        raise AssertionError(f"Expected INVALID_SIGMA failure, got rc={res.returncode}, stderr={res.stderr}")
    if sentinel.read_bytes() != b"%PDF-1.4 SENTINEL\n":
        raise AssertionError("Failure overwrote existing PDF output!")

    # 2. Invalid target identifier (shell injection / bad syntax)
    res_tgt = subprocess.run(
        [sys.executable, str(CLI_PATH), str(LAB_ROOT / "demos" / "MultiPanelGaussian.hs"),
         "--target", "figure; echo pwn", "-o", str(tmp_dir / "bad_tgt.pdf")],
        env=env, capture_output=True, text=True,
    )
    if res_tgt.returncode == 0:
        raise AssertionError("Expected invalid --target identifier to fail!")

    # 3. Invalid output format (.xyz)
    res_fmt = subprocess.run(
        [sys.executable, str(CLI_PATH), str(LAB_ROOT / "demos" / "MultiPanelGaussian.hs"),
         "-o", str(tmp_dir / "bad_fmt.xyz")],
        env=env, capture_output=True, text=True,
    )
    if res_fmt.returncode == 0:
        raise AssertionError("Expected unsupported .xyz output format to fail!")

    # 4. Explicit bad socket path
    bad_env = os.environ.copy()
    bad_env["MATHDRAW_SOCKET"] = str(tmp_dir / "no-such-daemon.sock")
    res_sock = subprocess.run(
        [sys.executable, str(CLI_PATH), str(LAB_ROOT / "demos" / "MultiPanelGaussian.hs"),
         "-o", str(tmp_dir / "bad_sock.pdf")],
        env=bad_env, capture_output=True, text=True,
    )
    if res_sock.returncode == 0:
        raise AssertionError("Expected explicit nonexistent MATHDRAW_SOCKET to fail!")

    print("  PASS: CLI/socket/format/preservation checks passed.")
    check_publication(tmp_dir)
    check_publication_recovery(tmp_dir)
    check_cli_formats(sock_path, tmp_dir)


def expect_rename_failure(staged, targets):
    try:
        cli.publish_outputs(staged, targets)
    except OSError as error:
        if "injected" not in str(error):
            raise
    else:
        raise AssertionError("Second rename failure went unnoticed")


def check_publication(tmp_dir: Path):
    target_dir = tmp_dir / "publication"
    target_dir.mkdir()
    targets = [target_dir / "draft.pdf", target_dir / "draft.svg"]
    targets[1].write_bytes(b"previous SVG")
    rename = os.replace

    def fail_svg(source, destination):
        if destination == targets[1]:
            raise OSError("injected second rename failure")
        rename(source, destination)

    for existing in (False, True):
        with tempfile.TemporaryDirectory(dir=target_dir) as directory:
            staged = [Path(directory) / "new.pdf", Path(directory) / "new.svg"]
            shutil.copyfile(REPO_ROOT / "assets/p35_samples/atlas_multipage.pdf", staged[0])
            staged[1].write_bytes(b'<svg xmlns="http://www.w3.org/2000/svg"/>')
            if existing:
                targets[0].write_bytes(b"previous PDF")
            with patch.object(os, "replace", side_effect=fail_svg):
                expect_rename_failure(staged, targets)
            if targets[0].exists() != existing or (existing and targets[0].read_bytes() != b"previous PDF"):
                raise AssertionError("The first file was not restored")
            if targets[1].read_bytes() != b"previous SVG":
                raise AssertionError("The second file changed")
    print("  PASS: a failed second rename preserves both existing and absent outputs")


def check_publication_recovery(tmp_dir: Path):
    directory = tmp_dir / "recovery"
    directory.mkdir()
    targets = [directory / "file.pdf", directory / "file.svg"]
    targets[0].write_bytes(b"saved PDF")
    targets[1].write_bytes(b"saved SVG")
    rename = os.replace

    run = subprocess.run

    def render(cmd, **kwargs):
        if cmd[0] != "driver":
            return run(cmd, **kwargs)
        shutil.copyfile(REPO_ROOT / "assets/p35_samples/atlas_multipage.pdf", cmd[1])
        Path(cmd[2]).write_bytes(b'<svg xmlns="http://www.w3.org/2000/svg"/>')
        return subprocess.CompletedProcess(cmd, 0)

    def fail_after_pdf(source, destination):
        if source.name != "result.pdf":
            raise OSError("injected publication and recovery failure")
        rename(source, destination)

    with patch.object(subprocess, "run", side_effect=render), patch.object(os, "replace", side_effect=fail_after_pdf):
        try:
            cli.render_outputs("driver", targets, {}, None)
        except cli.RecoveryError as exc:
            retained, = directory.glob(".mdlab_*")
            if str(retained) not in str(exc) or (retained / "previous.pdf").read_bytes() != b"saved PDF":
                raise AssertionError("The diagnostic must identify a usable backup") from exc
        else:
            raise AssertionError("Restoration failure went unnoticed")
    if targets[1].read_bytes() != b"saved SVG":
        raise AssertionError("The failed destination changed")
    print("  PASS: the original file survives a failed restoration")


def check_cli_formats(sock_path, tmp_dir):
    src = LAB_ROOT / "demos" / "MultiPanelGaussian.hs"
    env = dict(os.environ, MATHDRAW_SOCKET=str(sock_path))
    pdf = tmp_dir / "pair.pdf"
    pdf.write_bytes(b"initial PDF")
    svg = pdf.with_suffix(".svg")
    svg.mkdir()
    cmd = [sys.executable, str(CLI_PATH), str(src), "-o"]
    failed = subprocess.run([*cmd, str(pdf), "--both"], env=env, capture_output=True, text=True)
    if not failed.returncode or "regular file" not in failed.stderr or pdf.read_bytes() != b"initial PDF":
        raise AssertionError(f"Publishing to a directory must preserve the first output: {failed.stderr}")
    upper = tmp_dir / "single.SVG"
    subprocess.run([*cmd, str(upper)], env=env, check=True)
    if not ET.parse(upper).getroot().tag.endswith("svg"):
        raise AssertionError("Uppercase SVG output did not contain SVG")
    print("  PASS: invalid second destination and uppercase SVG")


def wait_for_change(path, digest):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if path.exists() and hashlib.sha256(path.read_bytes()).digest() != digest:
            return
        time.sleep(0.1)
    raise AssertionError(f"Watch did not publish a changed {path}")


def run_space_path_and_watch_test(sock_path: Path, tmp_dir: Path):
    print("[Watch] Local imports, nested edits, syntax errors and recovery under a path with spaces")
    space_dir = tmp_dir / "dir with spaces"
    src = space_dir / "SpaceFigure.hs"
    helper = space_dir / "Bar" / "Helpers.hs"
    helper.parent.mkdir(parents=True)
    out_pdf = space_dir / "out fig.pdf"
    good = """import MathDraw.Lab
import qualified Bar.Helpers as H
figure :: Figure
figure =
  plotWith (strokeOf steelBlue 1.4) Nothing sin (-3.14, 3.14)
    |> withAxes |> withTitle H.title |> withViewport 180 120 |> render2d
"""
    version = 'module Bar.Helpers where\ntitle :: String\ntitle = "Version one"\n'
    helper.write_text(version)
    src.write_text(good)
    run_cli_figure(sock_path, src, out_pdf)
    svg = out_pdf.with_suffix(".svg")
    verify_pdf_svg(out_pdf, svg, "space_path_single")
    tracked = cli.watch_dependencies(src, REPO_ROOT, LAB_ROOT, {src})
    if tracked != {src, helper}:
        raise AssertionError(f"Unexpected set of local module dependencies: {tracked}")
    digest = hashlib.sha256(svg.read_bytes()).digest()
    env = dict(os.environ, MATHDRAW_SOCKET=str(sock_path))
    cmd = [sys.executable, str(CLI_PATH), str(src), "--watch", "--both", "-o", str(out_pdf)]
    log = tmp_dir / "watch.log"
    with log.open("w") as report:
        proc = subprocess.Popen(cmd, env=env, stdout=report, stderr=report, text=True)
        try:
            wait_for_log(proc, log, "[watch] published")
            helper.write_text("module Bar.Helpers where\ntitle = (")
            wait_for_log(proc, log, "[watch] build/render failed")
            if hashlib.sha256(svg.read_bytes()).digest() != digest:
                raise AssertionError("Invalid helper changed the existing output")
            helper.write_text(version.replace("one", "three"))
            wait_for_change(svg, digest)
            verify_pdf_svg(out_pdf, svg, "nested_edit_recovery")
        finally:
            cli.stop_process(proc)


def wait_for_log(proc, log, message):
    deadline = time.monotonic() + 20
    while proc.poll() is None and time.monotonic() < deadline:
        if message in log.read_text():
            return
        time.sleep(0.1)
    raise AssertionError(f"Missing {message}\n{log.read_text()}")


def review_jobs():
    return [
        ("01_multi_panel_gaussian", LAB_ROOT / "demos" / "MultiPanelGaussian.hs", "figure"),
        ("02_quick_plot_2d", LAB_ROOT / "demos" / "QuickPlot2D.hs", "figure"),
        ("03_discontinuous_plot", LAB_ROOT / "demos" / "DiscontinuousPlot.hs", "figure"),
        ("04_helix_section_3d", LAB_ROOT / "demos" / "HelixSection3D.hs", "figure"),
        ("05_oblique_section", LAB_ROOT / "demos" / "ObliqueSection.hs", "figure"),
        ("06_cylinder_decal", LAB_ROOT / "demos" / "CylinderDecal.hs", "figure"),
        ("07_tangent_integral", LAB_ROOT / "demos" / "TangentIntegral.hs", "figure"),
        ("08_taylor_family", LAB_ROOT / "demos" / "TaylorFamily.hs", "figure"),
        ("09_geometry_marks", LAB_ROOT / "demos" / "GeometryMarks.hs", "figure"),
        ("10_phase_portrait", LAB_ROOT / "demos" / "PhasePortrait.hs", "figure"),
        ("11_gradient_contours", LAB_ROOT / "demos" / "GradientContours.hs", "figure"),
        ("12_normal_section", LAB_ROOT / "demos" / "NormalSection.hs", "figure"),
        ("12_normal_section_paper", LAB_ROOT / "demos" / "NormalSection.hs", "paper"),
        ("13_wave_split", LAB_ROOT / "demos" / "WaveSplit.hs", "figure"),
        ("14_torus_knot", LAB_ROOT / "demos" / "TorusKnot.hs", "figure"),
        ("15_net_study", LAB_ROOT / "demos" / "NetStudy.hs", "figure"),
        ("16_orbit_triptych", LAB_ROOT / "demos" / "OrbitMotion.hs", "figure"),
        ("16b_orbit_storyboard", LAB_ROOT / "demos" / "OrbitMotion.hs", "storyboard"),
        ("17_transform_comparison", LAB_ROOT / "demos" / "TransformComparison.hs", "figure"),
        ("18_theme_showcase", LAB_ROOT / "demos" / "ThemeShowcase.hs", "figure"),
        ("19_euclid_showcase", LAB_ROOT / "demos" / "EuclidShowcase.hs", "figure"),
        ("20_advanced_euclid", LAB_ROOT / "demos" / "AdvancedEuclid.hs", "figure"),
        ("21_geometric_scene", LAB_ROOT / "demos" / "GeometricSceneShowcase.hs", "figure"),
        ("22_auto_label_showcase", LAB_ROOT / "demos" / "AutoLabelShowcase.hs", "figure"),
        ("23_coaxial_pencils_showcase", LAB_ROOT / "demos" / "CoaxialPencilsShowcase.hs", "figure"),
        ("24_diffusion_curves_showcase", LAB_ROOT / "demos" / "DiffusionCurvesShowcase.hs", "figure"),
        ("25_pde_silk_veil", LAB_ROOT / "demos" / "PdeSilkVeilDemo.hs", "figure"),
        ("26_geometric_prover_theater", LAB_ROOT / "demos" / "GeometricProverTheater.hs", "figure"),
        ("27_manifold_showcase", LAB_ROOT / "demos" / "ManifoldShowcase.hs", "figure"),
        ("28_sketch_showcase", LAB_ROOT / "demos" / "SketchShowcase.hs", "figure"),
        ("29a_box_transform_lines", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "linesPage"),
        ("29b_box_transform_rdo", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "rdoPage"),
        ("29c_box_transform_wash", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "washPage"),
        ("29d_box_transform_sketch", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "sketchPage"),
        ("29e_box_transform_hatch", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "hatchPage"),
        ("29f_box_transform_animation", LAB_ROOT / "demos" / "BoxTransformShowcase.hs", "animationPage"),
        ("30_particle_showcase", LAB_ROOT / "demos" / "ParticleShowcase.hs", "figure"),
        ("31_saddle_lattice_3d", LAB_ROOT / "demos" / "SaddleLattice3D.hs", "figure"),
        ("style_01_paper", LAB_ROOT / "demos" / "StyleReplications.hs", "gauss01Paper"),
        ("style_07_textbook", LAB_ROOT / "demos" / "StyleReplications.hs", "work07Textbook"),
    ]


def check_builds(tmp_dir):
    ghc = cli.compiler(REPO_ROOT, LAB_ROOT)
    check_package_visibility(ghc, tmp_dir)
    check_manual_examples(ghc, tmp_dir)
    for sb_name, sb_file in [("ExperimentA", "ExperimentA.hs"), ("ExperimentB", "ExperimentB.hs")]:
        build_dir = tmp_dir / f"sb_{sb_name}"
        build_dir.mkdir(parents=True, exist_ok=True)
        cmd = [
            *ghc, "--make", "-no-link", "-O0", "-Wall", "-Werror", "-package", "directory",
            "-i" + str(LAB_ROOT / "sandbox"), "-outputdir", str(build_dir), str(LAB_ROOT / "sandbox" / sb_file),
        ]
        subprocess.run(cmd, cwd=LAB_ROOT, check=True)
        print(f"  PASS: {sb_name} compiled cleanly with -Wall -Werror.")


def run_checks(full):
    check_static_hygiene()
    subprocess.run([sys.executable, "-B", str(LAB_ROOT / "scripts/check_publication.py")], check=True)
    jobs = review_jobs()
    if not full:
        jobs = jobs[:4]
    with tempfile.TemporaryDirectory(prefix="mathdraw_lab_") as tmp, cli.private_daemon(REPO_ROOT) as (sock, _):
        tmp_dir = Path(tmp)
        run_labspec(sock, tmp_dir)
        if full:
            check_region_ink(tmp_dir)
            subprocess.run(['node', str(REPO_ROOT / 'scripts/audits/check_animation.js'),
                            '--projected-ink', str(tmp_dir / 'ink.mdva')], check=True)
        print(f"Rendering {len(jobs)} PDF and SVG pairs")
        for name, hs, tgt in jobs:
            pdf = tmp_dir / f"{name}.pdf"
            run_cli_figure(sock, hs, pdf, tgt)
            verify_pdf_svg(pdf, pdf.with_suffix(".svg"), name)
        run_negative_cli_tests(sock, tmp_dir)
        if full:
            check_builds(tmp_dir)
            run_space_path_and_watch_test(sock, tmp_dir)
    print(f"All requested Lab checks passed ({len(jobs)} figure pairs).")


def run_bench():
    print(f"=== MathDraw Lab Benchmark Suite ({platform.system()} {platform.machine()}, Python {platform.python_version()}) ===")
    ghc_v = subprocess.check_output(["ghc", "--version"], text=True).strip()
    print(f"Toolchain: {ghc_v}")
    for label, script in [
        ("Experiment A (Shared vs Non-Shared Split RPCs)", LAB_ROOT / "scripts" / "run_experiment_a.py"),
        ("Watch & Hot-Reload Benchmarks", LAB_ROOT / "scripts" / "bench_watch.py"),
        ("300-Frame Animation Long Run", LAB_ROOT / "scripts" / "bench_anim.py"),
    ]:
        print(f"\n--- Running: {label} ---")
        subprocess.run([sys.executable, str(script)], cwd=str(REPO_ROOT), check=True)
    print("\nALL BENCHMARKS COMPLETED.")


def main():
    parser = argparse.ArgumentParser(description="MathDraw Lab verification harness")
    parser.add_argument("--smoke", action="store_true", help="Fast smoke verification")
    parser.add_argument("--all", action="store_true", help="All registered figures, API, negative tests and watch verification")
    parser.add_argument("--bench", action="store_true", help="Run benchmark suite (Exp A, Watch, 300-frame Anim)")
    args = parser.parse_args()
    if args.smoke or args.all:
        run_checks(args.all)
    elif args.bench:
        run_bench()
    else:
        parser.print_help()
        sys.exit(2)


if __name__ == "__main__":
    main()
