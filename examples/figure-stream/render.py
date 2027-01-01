#!/usr/bin/env python3
"""Render a two-column CSV as a polyline using an installed MathDraw process."""
import argparse
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
from threading import Timer
from xml.etree import ElementTree

ROW = struct.Struct("<dd")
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


def pack_csv(path):
    data = bytearray()
    require(path.is_file() and path.stat().st_size <= 16 * 1024 * 1024,
            "Expected a regular CSV file no larger than 16 MiB")
    csv.field_size_limit(256)
    with path.open(encoding="utf-8-sig", newline="") as source:
        reader = csv.reader(source, strict=True)
        require(next(reader, None) == ["x", "y"], "Expected header: x,y")
        for row in reader:
            require(len(row) == 2, f"Expected two numbers on line {reader.line_num}")
            require(len(data) < MAX_ROWS * ROW.size, "More than 100000 data rows")
            x, y = map(float, row)
            require(math.isfinite(x) and math.isfinite(y), f"Nonfinite value on line {reader.line_num}")
            data.extend(ROW.pack(x, y))
    require(len(data) >= 2 * ROW.size, "A polyline needs at least two rows")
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


def exchange(proc, data, fig):
    caps = control(proc, {"op": "capabilities"})
    require((caps["protocol"], integers(caps, "version"), caps["encoding"]) == ("mathdraw.figure-stream", (1,), "f64le"),
            "Unsupported renderer protocol")
    require(fig["kind"] in caps["kinds"] and fig["format"] in caps["formats"], "Unsupported figure or format")
    limits = caps["limits"]
    input_cap, rows_cap, chunk_cap, output_cap = integers(limits, "maxInputBytes", "maxRows", "maxChunkBytes", "maxOutputBytes")
    require(len(data) <= min(MAX_INPUT, input_cap) and fig["rows"] <= rows_cap,
            "Figure exceeds input budget")
    chunk = min(256 * 1024, chunk_cap) // ROW.size * ROW.size
    require(chunk >= ROW.size, "Renderer chunk limit is smaller than one row")
    ack = control(proc, {"op": "begin", "figure": fig})
    require(integers(ack, "nextSeq", "rowBytes", "expectedBytes") == (0, ROW.size, len(data)), "Begin mismatch")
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
    require(type(size) is int and 0 < size <= min(output_cap, MAX_OUTPUT), "Invalid output size")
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
    data = pack_csv(args.source)
    fig = dict(version=1, kind="polyline2d", format=fmt, sizePt=[360, 200], rows=len(data) // ROW.size,
               xRange=args.x_range, yRange=args.y_range, xUnit=args.x_unit, yUnit=args.y_unit,
               sha256=hashlib.sha256(data).hexdigest())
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
    for axis in ("x", "y"):
        parser.add_argument(f"--{axis}-range", type=float, nargs=2, required=True, metavar=("MIN", "MAX"))
        parser.add_argument(f"--{axis}-unit", required=True)
    try:
        render(parser.parse_args())
    except (ValueError, OSError, KeyError, TypeError, csv.Error, ElementTree.ParseError) as exc:
        parser.exit(1, f"render: {exc}\n")


if __name__ == "__main__":
    main()
