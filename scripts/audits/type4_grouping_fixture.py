"""Generate a controlled pair of PDFs using qpdf. Only the grouping of the 64 paths changes."""
import base64
import itertools
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def stream(info, raw):
    return {"stream": {"dict": info, "data": base64.b64encode(raw).decode("ascii")}}


def gradient():
    info = {"/ShadingType": 4, "/ColorSpace": "/DeviceRGB", "/BitsPerCoordinate": 24,
            "/BitsPerComponent": 8, "/BitsPerFlag": 8, "/Decode": [0, 988, 0, 748, 0, 1, 0, 1, 0, 1]}
    # Two triangles span the page and supply the same colour field to every clip.
    records = bytes.fromhex("00 000000 000000 24407a  00 ffffff 000000 49c4bf "
                            "00 000000 ffffff e06b72  01 ffffff ffffff f5cf74")
    return stream(info, records)


def diamond(col, row):
    x, y = 74 + 120 * col, 59 + 90 * row
    return f"{x-28} {y} m {x} {y+23} l {x+28} {y} l {x} {y-23} l h\n"


def example(dest, grouping):
    commands = []
    resources = {}
    objects = {
        "obj:1 0 R": {"value": {"/Type": "/Catalog", "/Pages": "2 0 R"}},
        "obj:2 0 R": {"value": {"/Type": "/Pages", "/Kids": ["3 0 R"], "/Count": 1}},
        "obj:3 0 R": {"value": {"/Type": "/Page", "/Parent": "2 0 R", "/MediaBox": [0, 0, 988, 748],
                               "/Contents": "4 0 R", "/Resources": {"/Shading": resources}}},
        "trailer": {"value": {"/Root": "1 0 R", "/Size": 21}},
    }
    for i, (x, y) in enumerate(itertools.product(range(4), repeat=2)):
        resources[f"/S{i}"] = f"{i+5} 0 R"
        objects[f"obj:{i+5} 0 R"] = gradient()
        commands.append("q\n")
        for u, v in itertools.product(range(2), repeat=2):
            commands.append(diamond(grouping(x, u), grouping(y, v)))
        commands.append(f"W* n /S{i} sh Q\n")
    objects["obj:4 0 R"] = stream({}, "".join(commands).encode("ascii"))
    doc = {"qpdf": [{"jsonversion": 2, "pdfversion": "1.7"}, objects]}
    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "input.json"
        source.write_text(json.dumps(doc))
        subprocess.run(["qpdf", "--json-input", "--deterministic-id", "--compress-streams=n", source, dest],
                       check=True)


if __name__ == "__main__":
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    example(out / "local.pdf", lambda i, j: 2*i + j)
    example(out / "spread.pdf", lambda i, j: i + 4*j)
