"""Measure silhouettes and edge colours against the Type 4 reference pages."""
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image


CROP_RENDERER = Path(__file__).with_name("render_pdf_crop.c")
FIXTURES = Path(__file__).resolve().parents[2] / "assets" / "type4"
ACCEPTED_CONES = FIXTURES / "stress-accepted.pdf"
# Pixels/pt, x, y, width and height in pt from the top left of page one.
CONE_CROP = (8, 284, 245, 145, 110)
EDGE_CROPS = {
    "cylinder": (16, 175, 115, 36, 32),
    "chmutov": (11, 296, 80, 48, 25),
    "stress": (5, 284, 245, 145, 110),
}
STRESS_PANELS = {
    "sphere_cone": (4, 40, 50, 155, 138),
    "torus": (4, 274, 59, 160, 110),
    "cube_saddle": (4, 14, 250, 185, 116),
    "cones": EDGE_CROPS["stress"],
}


def before_pdf(name):
    return FIXTURES / f"{Path(name).stem}-before.pdf"


def render(mu, pdf, path, crop, aa=8):
    subprocess.run([mu, pdf, path, *map(str, crop), str(aa)], check=True)
    with Image.open(path) as image:
        return np.asarray(image, dtype=np.int16)


def edge_error(mu, pdf, crop, tmp):
    # Independent reference: average 6x6 samples of the unmodified scene.
    n = 6
    scale, x, y, w, h = crop
    before = before_pdf(pdf.name)
    high = render(mu, before, tmp / "hi.png", (n * scale, x, y, w, h))
    blocks = high.reshape(h * scale, n, w * scale, n, 3)
    mask = np.ptp(blocks, axis=(1, 3)).max(axis=2) >= 30
    if not mask.any():
        raise ValueError(f"empty edge sample in {pdf.name}")
    reference = blocks.mean(axis=(1, 3))[mask]

    def mae(source):
        low = render(mu, source, tmp / "low.png", crop)
        return round(float(np.abs(low[mask] - reference).mean()), 3)

    old, new = mae(before), mae(pdf)
    # Stress already had antialiased outlines. Require preservation there.
    limit = 1.05 if pdf.stem == "stress" else 0.6
    return dict(crop=crop, samples=int(mask.sum()), before=old, candidate=new,
                **{"pass": new <= limit * old})


def partial_samples(pixels):
    # Scan from white into the object, in both directions along each axis.
    # A hard edge jumps directly to the interior colour at the first sample.
    ink = 255 - pixels.min(axis=2)
    partial = total = 0
    for axis in (ink, ink.T):
        for scan in (axis, axis[:, ::-1]):
            outside, rim, inside = scan[:, :-2], scan[:, 1:-1], scan[:, 2:]
            valid = (outside <= 3) & (rim > 3) & (inside > 75)
            total += int(valid.sum())
            partial += int((valid & (rim < 0.95 * inside)).sum())
    if not total:
        raise ValueError("no silhouette transitions")
    return dict(partial=partial, total=total, ratio=round(partial / total, 5))


def check_silhouette(mu, pdf, crop, tmp):
    def measure(source, aa):
        return partial_samples(render(mu, source, tmp / "panel.png", crop, aa))

    old = measure(before_pdf(pdf.name), 8)
    new = measure(pdf, 8)
    hard = measure(pdf, 0)
    # Both the old AA result and an explicit AA-off control must be meaningful.
    ok = old["ratio"] > 0.8 and new["ratio"] >= old["ratio"] - 0.01 and hard["ratio"] < 0.1
    return dict(crop=crop, before=old, candidate=new, no_aa=hard, **{"pass": ok})
