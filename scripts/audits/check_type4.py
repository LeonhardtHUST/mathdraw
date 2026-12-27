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

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "smooth_Type4_outline"))
import verify as outline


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
    crop = outline.CROPS["stress"]["cones"]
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


def shading_work(pdf):
    # Inspect the operators and resource names written by MathDraw. Count a
    # repeated Form invocation each time, using its own resource dictionary.
    data = json.loads(subprocess.check_output([
        "qpdf", "--json=2", "--json-key=pages", "--json-key=qpdf",
        "--json-stream-data=inline", "--decode-level=generalized", pdf,
    ]))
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
    # At most one base draw and one masked draw per field in these single-use pages.
    ok = streams == work["type4"] > 0 and work["max_calls"] <= 2 and not images and size * 100 <= old * 106
    return {"before_bytes": old, "bytes": size, **work, "images": images, "pass": ok}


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
        writer.writerow(["pdf", "before_bytes", "after_bytes", "before_type4", "after_type4", "change_pct"])
        for name, a, sa in sources:
            b, sb, _ = pdf_stats(REVIEW / "stress/full" / name)
            totals += [a, b, sa, sb]
            writer.writerow([name, a, b, sa, sb, f"{(b / a - 1) * 100:.2f}"])
            if b * 100 > a * 106:
                increased.append(name)
        a, b, sa, sb = map(int, totals)
        writer.writerow(["TOTAL", a, b, sa, sb, f"{(b / a - 1) * 100:.2f}"])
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
