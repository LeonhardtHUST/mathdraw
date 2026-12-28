"""Study axis-aligned gaps in MathDraw's W* paths without rewriting a page."""
import base64
from functools import reduce
from itertools import accumulate
import json
from pathlib import Path
import re
import subprocess
import sys

GRID = 2048
START = b"0.00048828125 0 0 0.00048828125 0 0 cm\n"
END = re.compile(rb"W\*\nn\n2048 0 0 2048 0 0 cm\n(?:(q\n)?/SH\d+ sh|(/XO\d+) Do)\b")


def union(a, b):
    return min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])


def area(b):
    return (b[2] - b[0]) * (b[3] - b[1])


def bounds(path):
    if path == b"0 0 0 0 re\n":
        return []
    boxes = []
    points = []
    for line in path.splitlines():
        if line == b"h":
            x, y = zip(*points)
            boxes.append((min(x), min(y), max(x), max(y)))
            points = []
            continue
        x, y, op = line.split()
        if op != (b"l" if points else b"m"):
            raise ValueError(f"Unexpected contour operator: {line!r}")
        points.append((int(x), int(y)))
    if points or not boxes:
        raise ValueError("Expected closed rings")
    return boxes


def masks(objects):
    # MathDraw allocates distinct form names across a page. Solid-only
    # layers also have silhouettes, but consume no Type 4 stream.
    shaded_forms = set()
    for obj in objects.values():
        desc = obj.get("stream", {}).get("dict", obj.get("value"))
        if not isinstance(desc, dict):
            continue
        for name, ref in desc.get("/Resources", {}).get("/XObject", {}).items():
            form = objects["obj:" + ref]["stream"]["dict"]
            if form.get("/Resources", {}).get("/Shading"):
                shaded_forms.add(name.encode("ascii"))
    for obj in objects.values():
        stream = obj.get("stream")
        if not stream or "/ShadingType" in stream["dict"]:
            continue
        commands = base64.b64decode(stream["data"])
        for match in END.finditer(commands):
            if match[2] and match[2] not in shaded_forms:
                continue
            start = commands.rindex(START, 0, match.start()) + len(START)
            # A multi-paint form inherits the outer silhouette for its base.
            yield bool(match[1] or match[2]), bounds(commands[start:match.start()])


def savings(boxes):
    # Test one gap on either axis. Never split a closed subpath or detach its holes.
    for axis in (0, 1):
        ordered = sorted(boxes, key=lambda box: box[axis])
        prefix = list(accumulate(ordered, union))
        suffix = list(accumulate(reversed(ordered), union))[::-1]
        for a, b in zip(prefix, suffix[1:]):
            gap = b[axis] - a[axis + 2]
            if gap > 0:
                yield gap, area(prefix[-1]) - area(a) - area(b)


def inspect(file):
    raw = subprocess.check_output(["qpdf", "--json=2", "--json-key=qpdf", "--json-stream-data=inline", file])
    objects = json.loads(raw)["qpdf"][1]
    count = sum(o.get("stream", {}).get("dict", {}).get("/ShadingType") == 4 for o in objects.values())
    paths = list(masks(objects))
    if len(paths) != count:
        raise ValueError(f"{file}: {len(paths)} recognised masks for {count} streams")
    fixed = sum(base for base, _ in paths)
    empty = sum(not boxes for _, boxes in paths)
    total = sum(area(reduce(union, boxes)) for _, boxes in paths if boxes)
    gains = [list(savings(boxes)) for base, boxes in paths if boxes and not base]
    data = [file.stem, count, fixed, empty, len(gains), round(total / GRID**2, 3)]
    for gap in (0, 8):
        best = [max((n for width, n in options if width >= gap * GRID), default=0) for options in gains]
        data += [sum(n > 0 for n in best), round(100 * sum(best) / total, 2)]
        if gap == 8:
            data.append(round(100 * sum(sorted(best, reverse=True)[:50]) / total, 2))
    print(*data, sep="\t")


if __name__ == "__main__":
    print("sample\tstreams\tbase\tempty\tlocal\tbox_pt2\tcuts\tsaved_pct\tcuts_8pt\tsaved_pct_8pt\tbest50_pct_8pt")
    for name in sys.argv[1:]:
        inspect(Path(name))
