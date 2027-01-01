#!/usr/bin/env python3
"""Draw a numeric CSV with the local MathDraw figure-stream worker."""
import argparse
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile
from threading import Timer
from xml.etree import ElementTree

POLYLINE = "polyline2d"
NODAL = "triangles2d-vertex-scalar"
DENSE = "dense-polyline-v1"
HEADERS = {
    POLYLINE: "x,y",
    "segments2d": "x0,y0,x1,y1",
    "triangles2d-scalar": "x0,y0,x1,y1,x2,y2,value",
    NODAL: "x0,y0,v0,x1,y1,v1,x2,y2,v2",
}
ROWS = {kind: struct.Struct("<" + "d" * len(header.split(","))) for kind, header in HEADERS.items()}
DENSE_ROWS, DENSE_INPUT = 500_000, 8 * 1024 * 1024
NODAL_ROWS = 16_384
MAX_ROWS = 100_000
MAX_INPUT = 4 * 1024 * 1024
MAX_OUTPUT = 16 * 1024 * 1024
CONTROL = 8192


def require(condition, message):
    if not condition:
        raise ValueError(message)


def integers(record, *names):
    values = tuple(record[k] for k in names)
    require(all(type(v) is int and v >= 0 for v in values), "Expected unsigned integer fields")
    return values


def matches(actual, expected):
    # Ranges and sizes are JSON numbers. In Python, bool is also a subclass of int.
    if type(expected) in (int, float):
        return type(actual) in (int, float) and actual == expected
    if isinstance(expected, dict):
        return isinstance(actual, dict) and actual.keys() == expected.keys() and all(
            matches(actual[k], value) for k, value in expected.items())
    if isinstance(expected, list):
        return isinstance(actual, list) and len(actual) == len(expected) and all(
            matches(a, b) for a, b in zip(actual, expected))
    return type(actual) is type(expected) and actual == expected


def local_budget(kind, profile):
    if profile is not None:
        require(kind == POLYLINE and profile == DENSE, "Only polyline2d accepts dense-polyline-v1")
        return DENSE_ROWS, DENSE_INPUT
    return (NODAL_ROWS if kind == NODAL else MAX_ROWS), MAX_INPUT


def pack_csv(path, kind=POLYLINE, profile=None):
    data = bytearray()
    header, layout = HEADERS[kind].split(","), ROWS[kind]
    row_cap, byte_cap = local_budget(kind, profile)
    csv_cap = 32 if profile else 16
    require(path.is_file() and path.stat().st_size <= csv_cap * 1024 * 1024,
            f"Expected a regular CSV file no larger than {csv_cap} MiB")
    csv.field_size_limit(256)
    with path.open(encoding="utf-8-sig", newline="") as source:
        reader = csv.reader(source, strict=True)
        require(next(reader, None) == header, f"Expected header: {HEADERS[kind]}")
        for row in reader:
            require(len(row) == len(header), f"Expected {len(header)} numbers on line {reader.line_num}")
            require(len(data) + layout.size <= min(row_cap * layout.size, byte_cap), "Figure exceeds input budget")
            values = tuple(map(float, row))
            require(all(map(math.isfinite, values)), f"Nonfinite value on line {reader.line_num}")
            data.extend(layout.pack(*values))
    minimum = 2 if kind == POLYLINE else 1
    require(len(data) >= minimum * layout.size, f"{kind} needs at least {minimum} row(s)")
    return data


def control(proc, message, payload=b""):
    line = json.dumps(message, allow_nan=False, separators=(",", ":")).encode() + b"\n"
    require(len(line) <= CONTROL, "Control record exceeds local limit")
    proc.stdin.write(line)
    if payload:
        proc.stdin.write(payload)
    proc.stdin.flush()
    reply = proc.stdout.readline(CONTROL + 1)
    require(len(reply) <= CONTROL and reply.endswith(b"\n"), "Incomplete or oversized reply")
    record = json.loads(reply)
    require(isinstance(record, dict) and record.get("ok") is True, f"Renderer rejected {message['op']}: {record}")
    return record


def negotiated_limits(caps, fig):
    limits = caps["limits"]
    input_cap, rows_cap, chunk_cap, output_cap = integers(limits, "maxInputBytes", "maxRows", "maxChunkBytes", "maxOutputBytes")
    kind, profile = fig["kind"], fig.get("profile")
    local_rows, local_bytes = local_budget(kind, profile)
    if profile == DENSE:
        dense = caps.get("densePolyline", {})
        require(isinstance(dense, dict) and dense.get("profile") == DENSE, "Renderer lacks dense-polyline-v1")
        rows_cap, input_cap = integers(dense, "maxRows", "maxInputBytes")
    if kind == NODAL:
        field = caps.get("vertexScalar", {})
        require(isinstance(field, dict) and type(field.get("bands")) is int and field["bands"] == 16
                and field.get("equalAspectForSameUnits") is True,
                "Renderer lacks the 16-band vertex scalar view")
        rows_cap = min(rows_cap, integers(field, "maxRows")[0])
    return min(local_rows, rows_cap), min(local_bytes, input_cap), min(256 * 1024, chunk_cap), min(MAX_OUTPUT, output_cap)


def exchange(proc, data, fig):
    caps = control(proc, {"op": "capabilities"})
    require((caps["protocol"], integers(caps, "version"), caps["encoding"]) == ("mathdraw.figure-stream", (1,), "f64le"),
            "Unsupported renderer protocol")
    require(fig["kind"] in caps["kinds"] and fig["format"] in caps["formats"], "Unsupported figure or format")
    rows_cap, input_cap, chunk_cap, output_cap = negotiated_limits(caps, fig)
    width = ROWS[fig["kind"]].size
    require(len(data) <= input_cap and fig["rows"] <= rows_cap, "Figure exceeds input budget")
    chunk = chunk_cap // width * width
    require(chunk >= width, "Renderer chunk limit is smaller than one row")
    ack = control(proc, {"op": "begin", "figure": fig})
    require(integers(ack, "nextSeq", "rowBytes", "expectedBytes") == (0, width, len(data)), "Begin mismatch")
    for seq, start in enumerate(range(0, len(data), chunk)):
        part = memoryview(data)[start:start + chunk]
        ack = control(proc, {"op": "chunk", "seq": seq, "bytes": len(part)}, part)
        require(integers(ack, "nextSeq", "receivedBytes") == (seq + 1, start + len(part)), "Chunk mismatch")
    receipt = control(proc, {"op": "finish"})
    proc.stdin.close()
    media = {"svg": "image/svg+xml", "pdf": "application/pdf"}[fig["format"]]
    require(matches(receipt["figure"], fig) and integers(receipt, "rows") == (fig["rows"],)
            and receipt["inputSha256"] == fig["sha256"] and receipt["mediaType"] == media, "Figure identity mismatch")
    size = receipt["bytes"]
    require(type(size) is int and 0 < size <= output_cap, "Invalid output size")
    artifact = proc.stdout.read(size)
    require(len(artifact) == size and not proc.stdout.read(1), "Unexpected artifact length")
    require(hashlib.sha256(artifact).hexdigest() == receipt["sha256"], "Artifact digest mismatch")
    require(proc.wait() == 0, "Renderer exited unsuccessfully")
    if fig["format"] == "svg":
        require(ElementTree.fromstring(artifact).tag == "{http://www.w3.org/2000/svg}svg", "Invalid SVG root")
    return artifact, receipt


def render(args):
    fmt = args.output.suffix.lower().lstrip(".")
    require(fmt in {"svg", "pdf"}, "Output extension must be .svg or .pdf")
    require(args.source.resolve() != args.output.resolve() and not args.output.is_symlink(), "Unsafe output path")
    is_field = args.kind.startswith("triangles")
    require((args.value_range is not None) == is_field and (args.value_unit is not None) == is_field,
            "Both --value-range and --value-unit are required for triangles and forbidden for lines")
    data = pack_csv(args.source, args.kind, args.profile)
    size = args.size_pt or ([432, 300] if is_field else [360, 200])
    fig = dict(version=1, kind=args.kind, format=fmt, sizePt=size, rows=len(data) // ROWS[args.kind].size,
               xRange=args.x_range, yRange=args.y_range, xUnit=args.x_unit, yUnit=args.y_unit,
               sha256=hashlib.sha256(data).hexdigest())
    if is_field:
        fig.update(valueRange=args.value_range, valueUnit=args.value_unit)
    if args.profile:
        fig["profile"] = args.profile
    with subprocess.Popen([args.mathdraw, "figure-stream"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        stop = Timer(60, proc.kill)
        stop.start()
        try:
            artifact, receipt = exchange(proc, data, fig)
        finally:
            if proc.poll() is None:
                proc.kill()
            stop.cancel()
            stop.join()
    temp = tempfile.NamedTemporaryFile(dir=args.output.parent, delete=False)
    try:
        with temp:
            temp.write(artifact)
        os.replace(temp.name, args.output)
    finally:
        Path(temp.name).unlink(missing_ok=True)
    print(json.dumps(receipt, separators=(",", ":")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--mathdraw", default="mathdraw", help="Trusted MathDraw executable")
    parser.add_argument("--kind", choices=HEADERS, default=POLYLINE, help="Determines the required CSV header")
    parser.add_argument("--profile", choices=[DENSE], help="Opt in for a complete dense polyline")
    parser.add_argument("--size-pt", nargs=2, type=float, metavar=("WIDTH", "HEIGHT"))
    parser.add_argument("--value-range", nargs=2, type=float, metavar=("MIN", "MAX"), help="Triangle color scale")
    parser.add_argument("--value-unit", help="Triangle scalar unit")
    for axis in ("x", "y"):
        parser.add_argument(f"--{axis}-range", type=float, nargs=2, required=True, metavar=("MIN", "MAX"))
        parser.add_argument(f"--{axis}-unit", required=True)
    try:
        render(parser.parse_args())
    except (ValueError, OSError, KeyError, TypeError, csv.Error, ElementTree.ParseError) as exc:
        parser.exit(1, f"render: {exc}\n")


if __name__ == "__main__":
    main()
