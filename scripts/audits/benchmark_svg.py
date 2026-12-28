#!/usr/bin/env python3
"""Inspect paired SVG/PDF outputs and time local SVG parsing and painting."""

import argparse
import csv
import gzip
from pathlib import Path
import re
from statistics import median
import sys
from time import perf_counter
from xml.etree import ElementTree as ET


class Inventory:
    """Count definitions, not instances, and check references without building a DOM."""

    def __init__(self):
        self.ids = set()
        self.refs = set()
        self.counts = {"path": 0, "use": 0, "image": 0}
        self.viewport = None

    def start(self, name, attrs):
        tag = name.rsplit("}", 1)[-1]
        if self.viewport is None:
            if tag != "svg" or "viewBox" not in attrs:
                raise ValueError("Expected an SVG document with a viewBox")
            self.viewport = tuple(map(float, attrs["viewBox"].split()))
        if tag in self.counts:
            self.counts[tag] += 1
        ident = attrs.get("id")
        if ident:
            if ident in self.ids:
                raise ValueError(f"Duplicate id {ident}")
            self.ids.add(ident)
        for key, value in attrs.items():
            if key.rsplit("}", 1)[-1] == "href" and value.startswith("#"):
                self.refs.add(value[1:])
            if "url(#" in value:
                self.refs.update(re.findall(r"url\(#([^)]+)\)", value))

    def close(self):
        missing = self.refs - self.ids
        if missing:
            raise ValueError(f"Undefined references {sorted(missing)[:5]}")
        return self


def inspect(data):
    xml = ET.XMLParser(target=Inventory())
    xml.feed(data)
    return xml.close()


def renderer():
    import gi

    gi.require_version("Rsvg", "2.0")
    from gi.repository import Rsvg

    return Rsvg


def draw(doc, viewport, scale):
    import cairo

    w, h = (max(1, round(x * scale)) for x in viewport[2:])
    dest = renderer().Rectangle()
    dest.x = dest.y = 0
    dest.width, dest.height = w, h
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, w, h)
    ctx = cairo.Context(surface)
    start = perf_counter()
    if not doc.render_document(ctx, dest):
        raise ValueError("librsvg could not draw document")
    surface.flush()
    return surface, perf_counter() - start


def measure(data, viewport):
    rsvg = renderer()
    start = perf_counter()
    doc = rsvg.Handle.new_from_data(data)
    parse = perf_counter() - start
    first = draw(doc, viewport, 1)[1]
    redraw = draw(doc, viewport, 2)[1]
    return parse, parse + first, redraw


def check_grid(root):
    # The 300 pt field maps [-2,1] x [-1.5,1.5] around a 14 pt margin.
    # This rectangle is strictly inside the main cardioid. Even partial
    # coverage of triangle edges must show black, never the white paper.
    for n in (300, 500, 800):
        path = root / f"stress/full/09-gouraud-{n}-2048.svg"
        data = path.read_bytes()
        box = inspect(data).viewport
        if box != (0, 0, 328, 328):
            raise ValueError(f"Unexpected Mandelbrot viewport {box}")
        doc = renderer().Handle.new_from_data(data)
        for scale in (0.5, 1, 3):
            surface, _ = draw(doc, box, scale)
            pixels = memoryview(surface.get_data()).cast("I")
            stride = surface.get_stride() // 4
            x0, y0, x1, y1 = (round(v * scale) for v in (202, 151, 226, 175))
            bad = sum(pixels[y * stride + x] != 0xff000000 for y in range(y0, y1) for x in range(x0, x1))
            if bad:
                raise ValueError(f"{path} at {scale} px/pt contains {bad} nonblack interior pixels")
    print("Mandelbrot opaque coverage passed at 0.5, 1 and 3 px/pt", file=sys.stderr)


def inspect_pair(roots, rel, repeat):
    sizes = {}
    buffers = []
    viewport = None
    for prefix, root in roots:
        data = (root / rel).read_bytes()
        info = inspect(data)
        if viewport and viewport != info.viewport:
            raise ValueError("Viewport changed")
        viewport = info.viewport
        sizes[prefix + "bytes"] = len(data)
        sizes[prefix + "gzip6"] = len(gzip.compress(data, compresslevel=6, mtime=0))
        sizes.update({prefix + key: value for key, value in info.counts.items()})
        buffers.append((prefix, data))
    if repeat:
        samples = {prefix: [] for prefix, _ in roots}
        for i in range(repeat):
            for prefix, data in (reversed(buffers) if i % 2 else buffers):
                samples[prefix].append(measure(data, viewport))
        for prefix, values in samples.items():
            for name, series in zip(("parse_ms", "first_ms", "redraw_ms"), zip(*values)):
                sizes[prefix + name] = round(median(series) * 1000, 3)
    return sizes


def paths(args):
    source = args.baseline or args.root
    if args.manifest:
        with args.manifest.open() as stream:
            files = [Path(row["file"]) for row in csv.DictReader(stream, delimiter="\t")]
    else:
        files = [p.relative_to(source) for p in source.rglob("*.svg") if p.with_suffix(".pdf").is_file()]
    return sorted(p for p in files if re.search(args.filter, p.as_posix()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("review"))
    parser.add_argument("--baseline", type=Path, help="Another output tree containing the same relative names")
    parser.add_argument("--manifest", type=Path, help="Limit the run to the file column of a previous TSV")
    parser.add_argument("--filter", default="", help="Regular expression against relative SVG paths")
    parser.add_argument("--repeat", type=int, default=0, help="Time librsvg this many times per file (0 for sizes only)")
    parser.add_argument("--check-grid", action="store_true", help="Check the three full Mandelbrot grids in librsvg")
    args = parser.parse_args()
    if args.check_grid:
        check_grid(args.root)
    files = paths(args)
    if not files or args.repeat < 0:
        parser.error("Expected matching SVG files and a nonnegative repeat count")
    roots = ([("base_", args.baseline)] if args.baseline else []) + [("", args.root)]
    totals = {}
    for i, rel in enumerate(files):
        try:
            pdf_bytes = (args.root / rel.with_suffix(".pdf")).stat().st_size
            values = {"pdf_bytes": pdf_bytes, **inspect_pair(roots, rel, args.repeat)}
        except Exception as exc:
            raise ValueError(f"Failed to measure {rel}") from exc
        if not i:
            writer = csv.DictWriter(sys.stdout, fieldnames=["file", *values], delimiter="\t", lineterminator="\n")
            writer.writeheader()
        writer.writerow({"file": rel.as_posix(), **values})
        sys.stdout.flush()
        for field, n in values.items():
            totals[field] = totals.get(field, 0) + n
    print(f"{len(files)} files", {k: round(v, 3) for k, v in totals.items()}, file=sys.stderr)


if __name__ == "__main__":
    main()
