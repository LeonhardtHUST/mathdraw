#!/usr/bin/env python3
"""Check real Type 4 pages after assemble_review.py --run --full --animations sample."""
import argparse
import base64
from collections import Counter
import csv
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import numpy as np

import type4_outline as outline

ROOT = Path(__file__).resolve().parents[2]


REVIEW = ROOT / "review"
HALVORSEN = "23-halvorsen-attractor.pdf"
EVERSION = REVIEW / "animations/sample/sphere-eversion/sphere_eversion_sample_s35.pdf"
PAGES = {
    "cylinder.pdf": "stress/full/18-cylinder-geodesics.pdf",
    "chmutov.pdf": "chmutov_surface_demo.pdf",
    "stress.pdf": "type4_clip_stress_demo.pdf",
    "blender_uv_sphere.pdf": "blender_uv_sphere.pdf",
    HALVORSEN: f"stress/full/{HALVORSEN}",
}
# Interior samples from the approved tube rendering, in a 3 px/pt page.
# These cover separate bends, out of reach of the contour antialiasing filter.
BENDS = [
    (685, 115, (150, 173, 198)), (768, 143, (187, 211, 219)),
    (797, 270, (89, 97, 183)), (577, 607, (97, 110, 189)),
    (843, 629, (75, 86, 138)), (279, 835, (80, 87, 176)),
    (855, 669, (77, 87, 150)), (276, 850, (71, 77, 164)),
    (668, 855, (79, 90, 157)), (1012, 1007, (91, 102, 184)),
]


def check_bends(mu, pdf, tmp):
    image = outline.render(mu, pdf, tmp / "bends.png", (3, 0, 0, 468, 468))
    errors = [int(np.abs(image[y, x] - rgb).max()) for x, y, rgb in BENDS]
    return {"max_rgb_errors": errors, "pass": max(errors) <= 16}


def check_crossing(mu, pdf, tmp):
    # The thin light slivers are device-pixel errors. Compare every pixel
    # in the crossing to the integral of the same page at 4x resolution.
    s, x, y, w, h = 12, 292, 272, 54, 22
    low = outline.render(mu, pdf, tmp / "crossing.png", (s, x, y, w, h))
    high = outline.render(mu, pdf, tmp / "reference.png", (s * 4, x, y, w, h))
    ref = high.reshape(h * s, 4, w * s, 4, 3).mean(axis=(1, 3))
    excess = (low - ref).max(axis=2)
    return {"max_excess": float(excess.max()), "bright_pixels": int((excess > 64).sum()),
            "pass": bool(excess.max() <= 64)}


def check_cones(mu, pdf, tmp):
    # Losing one pixel of a dark rim barely changes a whole-panel average.
    # Exclude antialiased edge samples from the foreground/background test.
    crop = outline.CONE_CROP
    old = outline.render(mu, outline.ACCEPTED / "stress.pdf", tmp / "cones-ref.png", crop).min(axis=2)
    new = outline.render(mu, pdf, tmp / "cones.png", crop).min(axis=2)
    missing = int(((old < 90) & (new > 230)).sum())
    extra = int(((new < 90) & (old > 230)).sum())
    return {"missing": missing, "extra": extra, "pass": missing == extra == 0}


def check_background(mu, pdf, tmp):
    page = outline.render(mu, pdf, tmp / "card.png", (1, 0, 0, 388, 388))
    # The inset is white outside the rounded card, including the former frame.
    margin = int(page[14:29, 16:372].min())
    grey = page[40:60, 60:90]
    error = int(np.abs(grey - (139, 139, 140)).max())
    return {"margin_min": margin, "grey_error": error, "pass": margin >= 253 and error <= 2}


def pdf_stats(pdf):
    # MathDraw writes shading dictionaries as uncompressed indirect objects.
    data = pdf.read_bytes()
    streams = len(re.findall(rb"/ShadingType\s+4\b", data))
    images = len(re.findall(rb"/Subtype\s*/Image\b", data))
    return len(data), streams, images


def pdf_objects(pdf):
    return json.loads(subprocess.check_output([
        "qpdf", "--json=2", "--json-key=pages", "--json-key=qpdf",
        "--json-stream-data=inline", "--decode-level=generalized", pdf,
    ]))


def shading_work(pdf):
    # Inspect the operators and resource names written by MathDraw. Count a
    # repeated Form invocation each time, using its own resource dictionary.
    data = pdf_objects(pdf)
    objects = data["qpdf"][1]
    streams = {k[4:]: v["stream"] for k, v in objects.items() if "stream" in v}
    sizes = {ref: len(base64.b64decode(s["data"])) for ref, s in streams.items()
             if s["dict"].get("/ShadingType") == 4}
    visits = Counter()

    def dictionary(value):
        # The TeX wrapper around a MathDraw form uses indirect resources.
        return objects["obj:" + value]["value"] if isinstance(value, str) else value

    def visit(ref, resources):
        stream = streams[ref]
        resources = dictionary(stream["dict"].get("/Resources", resources))
        operators = re.findall(rb"(/\w+)\s+(sh|Do)\b", base64.b64decode(stream["data"]))
        for name, op in operators:
            key = name.decode("ascii")
            if op == b"sh":
                visits[dictionary(resources["/Shading"])[key]] += 1
            else:
                child = dictionary(resources["/XObject"])[key]
                if streams[child]["dict"]["/Subtype"] == "/Form":
                    visit(child, resources)

    for page in data["pages"]:
        resources = objects["obj:" + page["object"]]["value"]["/Resources"]
        for ref in page["contents"]:
            visit(ref, resources)
    if visits.keys() != sizes.keys():
        raise ValueError(f"{pdf}: unused or unrecognised shadings")
    return {"type4": len(sizes), "calls": sum(visits.values()), "max_calls": max(visits.values(), default=0),
            "vertex_bytes": sum(sizes.values()), "visited_bytes": sum(n * sizes[i] for i, n in visits.items())}


def check_pdf(pdf, old):
    subprocess.run(["qpdf", "--check", pdf], check=True, stdout=subprocess.DEVNULL)
    size, streams, images = pdf_stats(pdf)
    work = shading_work(pdf)
    # Each field is painted exactly once on these single-use pages.
    single_use = streams == work["type4"] > 0 and work["calls"] == streams and work["max_calls"] == 1
    within_size = size * 100 <= old * 106
    return {"before_bytes": old, "bytes": size, "change_bytes": size - old, **work, "images": images,
            "single_use": single_use, "within_size": within_size, "pass": single_use and not images and within_size}


def check_eversion(mu, pdf, tmp):
    # Interior patches in the coral and blue lobes and inside the lower fold.
    # Test both the expected fill and excess brightness over four neighbours.
    patches = [(510, 175, 636, 210, (184, 145, 124)), (333, 211, 394, 228, (139, 173, 193)),
               (437, 451, 551, 481, (107, 75, 64))]
    peaks, errors = [], []
    for s in (1, 2):
        a = outline.render(mu, pdf, tmp / "fold.png", (s, 0, 0, 988, 748))
        high = 4 * a[1:-1, 1:-1] - a[2:, 1:-1] - a[:-2, 1:-1] - a[1:-1, :-2] - a[1:-1, 2:]
        for x, y, x2, y2, color in patches:
            peaks.append(float(high[s*y-1:s*y2-1, s*x-1:s*x2-1].max()) / 4)
            mean = a[s*y:s*y2, s*x:s*x2].mean(axis=(0, 1))
            errors.append(round(float(np.abs(mean - color).max()), 2))
    return {"bright_peaks": peaks, "mean_color_errors": errors, "pass": max(peaks) <= 12 and max(errors) <= 4}


def check_split_outlines(mu, pdf, tmp):
    # In the middle panel the vertical edge falls behind the blue shell.
    # Count distinct dashes along it and along the rear arc of the bottom rim.
    s = 6
    image = outline.render(mu, pdf, tmp / "split.png", (s, 330, 100, 70, 80))
    gold = (image[:, :, 0] > 200) & (image[:, :, 1] > 145) & (image[:, :, 2] < 120)
    side = gold[6*s:63*s, s:5*s].any(axis=1)
    rim = gold[52*s:72*s, 14*s:60*s].any(axis=0)
    counts = [int(np.count_nonzero(a[1:] & ~a[:-1])) for a in (side, rim)]
    # A period of 3.1 pt gives about 18 and 15 strokes in the two spans.
    return {"dashes": counts, "pass": 17 <= counts[0] <= 19 and 14 <= counts[1] <= 16}


def check_knot_fill(mu, pdf, tmp):
    # Green is low on the red tube. Separate antialiased clips expose the
    # white page as narrow positive peaks even far from the tube outline.
    peaks = []
    for scale in (6, 12):
        image = outline.render(mu, pdf, tmp / "knot.png", (scale, 139, 79, 55, 20))
        red, green = image[:, :, 0], image[:, :, 1]
        interior = (red - green > 70)[1:-1, 1:-1]
        high = 4 * green[1:-1, 1:-1] - green[2:, 1:-1] - green[:-2, 1:-1] - green[1:-1, 2:] - green[1:-1, :-2]
        peaks.append(float(high[interior].max()) / 4)
    return {"bright_peaks": peaks, "pass": max(peaks) <= 12}


def check_tuning_outline(mu, pdf, tmp):
    # The central four dashes are seen through the cone. Compare against
    # the same columns slightly above the rim, away from the cone edges.
    image = outline.render(mu, pdf, tmp / "tuning.png", (10, 120, 104, 16, 2))
    contrast = image[8, :, 0] - image[2, :, 0]
    ink = np.flatnonzero(contrast > 12)
    widths = [len(run) for run in np.split(ink, np.flatnonzero(np.diff(ink) > 1) + 1)]
    return {"dash_widths": widths, "pass": len(widths) == 4 and all(20 <= w <= 32 for w in widths)}


def check_boy_grid(mu, pdf, tmp):
    # Each scanline crosses a dark meridian on the front lobe. Both spans
    # end before the fold where a different sheet really does hide the ink.
    gaps = []
    for scale in (6, 12):
        image = outline.render(mu, pdf, tmp / "boy.png", (scale, 748, 145, 74, 61))
        for start in (0, 58):
            blue = image[:, start * scale:(start + 16) * scale, 2]
            contrast = np.median(blue, axis=1) - blue.min(axis=1)
            gaps.append(int(np.count_nonzero(contrast < 40)))
    return {"missing_rows": gaps, "pass": max(gaps) == 0}


def check_costa_fill(mu, pdf, tmp):
    # Inside the folded sheet a leaking background pixel is brighter
    # than both of its horizontal or vertical neighbours. Include low
    # zoom where a pixel centre can lie far outside a sloping edge.
    peaks = []
    for scale in (2, 3, 4, 5, 6, 8, 12):
        image = outline.render(mu, pdf, tmp / "costa.png", (scale, 94, 130, 80, 47))
        center = image[1:-1, 1:-1]
        pairs = [(image[:-2, 1:-1], image[2:, 1:-1]), (image[1:-1, :-2], image[1:-1, 2:])]
        peaks.append(max(int((center - np.maximum(a, b)).max()) for a, b in pairs))
    return {"bright_peaks": peaks, "pass": max(peaks) <= 50}


def saved_group(ops):
    # MathDraw emits a separate saved graphics state for surface ink,
    # strokes and labels. Isolate the actual surface without its UV grid.
    depth = 0
    for token in re.finditer(rb"(?m)^[qQ]$", ops):
        depth += 1 if token[0] == b"q" else -1
        if depth == 0:
            return ops[:token.end()] + b"\n"
    raise ValueError("Unbalanced graphics state")


def blacken_shadings(objects):
    # Keep the flags, shared vertices and coordinates of the actual stream.
    for obj in objects.values():
        mesh = obj.get("stream", {})
        desc = mesh.get("dict", {})
        if desc.get("/ShadingType") != 4:
            continue
        if desc["/BitsPerFlag"] != 8 or desc["/BitsPerComponent"] != 8 or desc["/ColorSpace"] != "/DeviceRGB":
            raise ValueError("Unexpected Type 4 vertex format")
        record = 4 + desc["/BitsPerCoordinate"] // 4
        raw = bytearray(base64.b64decode(mesh["data"]))
        for channel in range(1, 4):
            raw[record - channel::record] = bytes(len(raw) // record)
        mesh["data"] = base64.b64encode(raw).decode("ascii")


def triptych_pages(pdf, tmp):
    data = pdf_objects(pdf)
    objects = data["qpdf"][1]
    ref, = data["pages"][0]["contents"]
    page = objects["obj:" + ref]["stream"]
    ops = base64.b64decode(page["data"])
    resources = objects["obj:" + data["pages"][0]["object"]]["value"]["/Resources"]
    colours, forms, expected = [], [], []
    for panel in re.finditer(rb"(?m)^\d+ 14 300 340 re\nW\nn\n", ops):
        ink = saved_group(ops[panel.end():])
        outer, clip, body = ink.partition(b"W*\nn\n")
        calls = re.findall(rb"(/\w+) Do\b", body)
        if not clip or len(calls) != 1 or b" sh\n" in body:
            raise ValueError("Expected one clipped surface form in each panel")
        ref = resources["/XObject"][calls[0].decode("ascii")]
        form = objects["obj:" + ref]["stream"]
        if form["dict"].get("/Subtype") != "/Form" or b" sh\n" not in base64.b64decode(form["data"]):
            raise ValueError("Missing gradients inside surface form")
        forms.append(form)
        start = b"q\n" + panel[0]
        colours.append(start + ink + b"Q\n")
        expected.append(start + outer + b"0 g\nf*\nQ\nQ\nQ\n")
    if len(forms) != 3:
        raise ValueError("Expected the Costa, Hopf and Boy panels")

    def write(name, contents):
        page["data"] = base64.b64encode(b"".join(contents)).decode("ascii")
        source = tmp / "coverage.json"
        source.write_text(json.dumps({"qpdf": data["qpdf"]}))
        target = tmp / f"{name}.pdf"
        subprocess.run(["qpdf", "--json-input", source, target], check=True)
        return target

    original = write("colours", colours)
    blacken_shadings(objects)
    for form in forms:
        ink = re.sub(rb"[\d.]+ [\d.]+ [\d.]+ rg\n", b"0 g\n", base64.b64decode(form["data"]))
        form["data"] = base64.b64encode(ink).decode("ascii")
    return original, write("ink", colours), write("silhouette", expected)


def check_triptych_coverage(mu, ink, silhouette, tmp):
    # With all ink set to black, rendering the entire mesh must reproduce
    # the exact coverage of a single even-odd fill, including every hole.
    panels = ("costa", "hopf", "boy")
    leaks = {label: [] for label in panels}
    scales = (0.125, 0.25, 0.333, 0.5, 0.75, 1, 1.3, 2, 3, 4)
    for scale in scales:
        crop = (scale, 0, 0, 952, 368)
        actual = outline.render(mu, ink, tmp / "ink.png", crop)[:, :, 0]
        expected = outline.render(mu, silhouette, tmp / "silhouette.png", crop)[:, :, 0]
        if expected.min() != 0:
            raise ValueError("Empty reference silhouette")
        for name, delta in zip(panels, np.split(actual - expected, [round(320 * scale), round(632 * scale)], axis=1)):
            leaks[name].append(int(np.count_nonzero(delta)))
    return {"scales": scales, "different_pixels": leaks, "pass": all(not any(v) for v in leaks.values())}


def check_triptych_colours(mu, pdf, tmp):
    # Compare native colour to a 4x4 supersample of the same vector ink.
    # Exclude the white background and pixels touching the outer contour.
    crops = {"costa": (48, 88, 224, 200), "hopf": (336, 96, 248, 176), "boy": (648, 88, 272, 240)}
    scales = (0.5, 1, 2, 3)
    peaks = {name: [] for name in crops}
    for name, rect in crops.items():
        for scale in scales:
            native = outline.render(mu, pdf, tmp / "native.png", (scale, *rect))
            high = outline.render(mu, pdf, tmp / "supersample.png", (4 * scale, *rect))
            h, w = native.shape[:2]
            samples = high.reshape(h, 4, w, 4, 3)
            inside = (samples.min(axis=4) < 250).all(axis=(1, 3))
            diff = native - samples.mean(axis=(1, 3))
            # All channels must rise together to count as a white speck.
            peaks[name].append(float(diff[inside].min(axis=1).max()))
    return {"scales": scales, "bright_peaks": peaks, "pass": max(map(max, peaks.values())) <= 50}


def check_shared_edges(mu, pdf, tmp, samples):
    # A legitimate step between adjoining facets is monotone across the
    # edge. A third, darker surface showing through is below BOTH sides.
    dips, errors = [], []
    for crop, rgb in samples:
        for scale in (8, 16):
            image = outline.render(mu, pdf, tmp / "shared.png", (scale, *crop))
            center = image[1:-1, 1:-1]
            pairs = [(image[:-2, 1:-1], image[2:, 1:-1]), (image[1:-1, :-2], image[1:-1, 2:]),
                     (image[:-2, :-2], image[2:, 2:]), (image[:-2, 2:], image[2:, :-2])]
            dips.append(max(int((np.minimum(a, b) - center).max()) for a, b in pairs))
            errors.append(round(float(np.abs(image.mean(axis=(0, 1)) - rgb).max()), 2))
    return {"dark_dips": dips, "mean_color_errors": errors, "pass": max(dips) <= 8 and max(errors) <= 8}


def check_bearing(mu, pdf, tmp):
    # The raceway highlight and the cylindrical shoulder on the right.
    return check_shared_edges(mu, pdf, tmp, [
        ((535, 203, 11, 25), (220, 222, 225)), ((566, 205, 10, 26), (127, 136, 148)),
    ])


def check_extruded_text(mu, pdf, tmp):
    # Side walls of three gold glyphs, clear of the top and bottom outlines.
    return check_shared_edges(mu, pdf, tmp, [
        ((435, 321, 8, 5), (153, 114, 42)), ((474, 321, 5, 6), (154, 115, 42)),
        ((454, 317, 4, 5), (160, 119, 44)),
    ])


def audit(mu, tmp):
    sizes = {HALVORSEN: 1329445, "blender_uv_sphere.pdf": 1607966}  # 3284da4
    report = {name: check_pdf(tmp / name, sizes[name] if name in sizes else (outline.BEFORE / name).stat().st_size)
              for name in PAGES}
    for stem, crop in outline.EDGE_CROPS.items():
        report[f"{stem}_edge"] = outline.edge_error(mu, tmp / f"{stem}.pdf", crop, tmp)
    for name, crop in outline.STRESS_PANELS.items():
        report[f"stress_{name}"] = outline.check_silhouette(mu, tmp / "stress.pdf", crop, tmp)
    report["bends"] = check_bends(mu, tmp / HALVORSEN, tmp)
    report["crossing"] = check_crossing(mu, tmp / HALVORSEN, tmp)
    report["cone_coverage"] = check_cones(mu, tmp / "stress.pdf", tmp)
    report["background"] = check_background(mu, tmp / "cylinder.pdf", tmp)
    return report


def stress_baseline(baseline):
    if baseline is not None:
        for pdf in sorted(baseline.glob("*.pdf")):
            size, streams, _ = pdf_stats(pdf)
            yield pdf.name, size, streams
        return
    # v0.1.0 full stress set and pre-smoothing examples 18-23.
    with Path(__file__).with_name("type4_sizes.tsv").open(encoding="utf-8") as f:
        for row in csv.DictReader(f, delimiter="\t"):
            yield row["pdf"], int(row["bytes"]), int(row["type4"])


def compare_stress(baseline, out):
    sources = list(stress_baseline(baseline))
    if not sources:
        raise ValueError(f"No stress PDFs in {baseline}")
    totals = np.zeros(4, dtype=np.int64)
    increased = []
    with (out / "size-report.tsv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, delimiter="\t", lineterminator="\n")
        writer.writerow(["pdf", "before_bytes", "after_bytes", "before_type4", "after_type4",
                         "change_bytes", "change_pct"])
        for name, a, sa in sources:
            b, sb, _ = pdf_stats(REVIEW / "stress/full" / name)
            totals += [a, b, sa, sb]
            writer.writerow([name, a, b, sa, sb, b - a, f"{(b / a - 1) * 100:.2f}"])
            if b * 100 > a * 106:
                increased.append(name)
        a, b, sa, sb = map(int, totals)
        writer.writerow(["TOTAL", a, b, sa, sb, b - a, f"{(b / a - 1) * 100:.2f}"])
    return {"count": len(sources), "before_bytes": a, "bytes": b, "before_type4": sa,
            "type4": sb, "over_6_percent": increased, "pass": not increased}


def compare_book(baseline):
    current = REVIEW / "mathdraw_demos.pdf"

    def pages(path):
        return int(subprocess.check_output(["qpdf", "--show-npages", path]))

    a, b = baseline.stat().st_size, current.stat().st_size
    old_pages, new_pages = pages(baseline), pages(current)
    return {"before_pages": old_pages, "pages": new_pages, "before_bytes": a, "bytes": b,
            "pass": new_pages >= old_pages and b * 100 <= a * 106}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidate", type=Path, help="Directory containing the five short PDF filenames")
    parser.add_argument("--stress-baseline", type=Path, help="Compare matching files in review/stress/full")
    parser.add_argument("--book-baseline", type=Path, help="Compare review/mathdraw_demos.pdf to a release PDF")
    parser.add_argument("--eversion", type=Path, help="Check the full-size sphere eversion s35 PDF")
    args = parser.parse_args()
    out = ROOT / "target/visibility-audit/type4"
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as folder:
        tmp = Path(folder)
        mu = tmp / "render"
        subprocess.run(["cc", "-std=c11", "-O2", outline.ROOT / "render.c", "-o", mu, "-lmupdf"], check=True)
        for name, source in PAGES.items():
            shutil.copyfile(args.candidate / name if args.candidate else REVIEW / source, tmp / name)
        report = audit(mu, tmp)
        if not args.candidate:
            report["bearing"] = check_bearing(mu, REVIEW / "bearing_608_exploded.pdf", tmp)
            report["extruded_text"] = check_extruded_text(mu, REVIEW / "bidi_text_extrude_3d.pdf", tmp)
            report["tuning_outline"] = check_tuning_outline(mu, REVIEW / "phase39_tuning_demo.pdf", tmp)
            report["boy_grid"] = check_boy_grid(mu, REVIEW / "diff_geom_triptych.pdf", tmp)
            report["costa_fill"] = check_costa_fill(mu, REVIEW / "diff_geom_triptych.pdf", tmp)
            colours, ink, silhouette = triptych_pages(REVIEW / "diff_geom_triptych.pdf", tmp)
            report["triptych_coverage"] = check_triptych_coverage(mu, ink, silhouette, tmp)
            report["triptych_colours"] = check_triptych_colours(mu, colours, tmp)
            report["split_outlines"] = check_split_outlines(mu, REVIEW / "core_surface_split_demo.pdf", tmp)
            report["knot_fill"] = check_knot_fill(mu, REVIEW / "lab/14_torus_knot.pdf", tmp)
        if args.eversion or not args.candidate:
            frame = args.eversion or EVERSION
            work = check_pdf(frame, 2641726)  # The reported file from 4642abb.
            work["pass"] &= work["visited_bytes"] <= 8957250  # v0.1.0, page 116.
            report["eversion"] = work
            report["eversion_seams"] = check_eversion(mu, frame, tmp)
    if not args.candidate or args.stress_baseline:
        report["stress_size"] = compare_stress(args.stress_baseline, out)
        report["six_hundred_cell"] = check_pdf(REVIEW / "stress/full/21-six-hundred-cell.pdf", 742711)
    if args.book_baseline:
        report["book_size"] = compare_book(args.book_baseline)
    (out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    for name, check in report.items():
        print(name, check)
    if failures := [name for name, check in report.items() if not check["pass"]]:
        sys.exit(f"Failed checks: {', '.join(failures)}")


if __name__ == "__main__":
    main()
