#!/usr/bin/env python3
"""Optional independent SDK smoke/benchmark. Requires the MCP Python client only for this test."""
import argparse
import asyncio
import hashlib
import importlib.metadata
import json
import math
from pathlib import Path
import platform
import statistics
import struct
import sys
import tempfile
import time

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

ADAPTER = Path(__file__).resolve().parents[1] / "mathdraw_mcp"

def encoded(value):
    return json.dumps(value, separators=(",", ":"), allow_nan=False).encode()

def digest(data):
    return hashlib.sha256(data).hexdigest()

def prepare(job, rows):
    (job / "inputs").mkdir(mode=0o700)
    points = [(i / (rows - 1), math.sin(37 * i / (rows - 1))) for i in range(rows)]
    data = b"".join(struct.pack("<dd", *pair) for pair in points)
    (job / "inputs" / "signal.f64le").write_bytes(data)
    figure = dict(kind="polyline2d", rows=rows, format="svg", sizePt=[360,180], xRange=[0,1], yRange=[-1,1],
                  version=1, xUnit="s", yUnit="V", sha256=digest(data))
    return {"dataRef":"signal", "figure":figure}, len(data), len(encoded(points))

async def trial(client, args, job):
    start = time.perf_counter()
    out = await client.call_tool("mathdraw_render", args)
    elapsed = round((time.perf_counter() - start) * 1000, 2)
    if out.isError:
        raise RuntimeError(out.content)
    receipt = json.loads(out.content[0].text)
    actual = digest((job / receipt["artifactPath"]).read_bytes())
    if receipt["inputSha256"] != args["figure"]["sha256"] or actual != receipt["sha256"]:
        raise RuntimeError("local independent hash mismatch")
    checked = await client.call_tool("mathdraw_artifact_verify", {"artifactRef":receipt["artifactRef"], "sha256":actual})
    if checked.isError or json.loads(checked.content[0].text)["status"] != "BYTE_IDENTITY_VERIFIED":
        raise RuntimeError("MCP verification failed")
    return elapsed, len(out.content[0].text.encode()), receipt["bytes"]

async def run(binary, rows, profile):
    with tempfile.TemporaryDirectory() as name:
        job = Path(name)
        args, input_bytes, inline = prepare(job, rows)
        params = StdioServerParameters(command=sys.executable,
            args=["-I", "-B", str(ADAPTER), "--root", name, "--mathdraw", str(binary)])
        frame = dict(jsonrpc="2.0", method="tools/call", id=3, params={"name":"mathdraw_render","arguments":args})
        async with stdio_client(params) as (reader, writer):
            async with ClientSession(reader, writer) as client:
                init = await client.initialize()
                tools = await client.list_tools()
                results = [await trial(client, args, job) for _ in range(3)]
        times, receipts, artifacts = zip(*results)
        return dict(mcpSdk=importlib.metadata.version("mcp"), protocol=init.protocolVersion,
                    tools=[tool.name for tool in tools.tools], buildProfile=profile,
                    machine=platform.machine(), kernel=platform.release(),
                    binarySha256=digest(binary.read_bytes()), rows=rows, inputBytes=input_bytes,
                    inlineRowsJsonBytes=inline, renderArgumentsJsonBytes=len(encoded(args)),
                    exampleRequestFrameBytes=len(encoded(frame)) + 1, receiptTextBytes=receipts,
                    artifactBytes=artifacts, elapsedRenderMs=times, medianRenderMs=statistics.median(times))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mathdraw", type=Path, required=True)
    parser.add_argument("--build-profile", required=True, choices=["debug", "release"])
    parser.add_argument("--rows", type=int, default=20000)
    opts = parser.parse_args()
    if not 2 <= opts.rows <= 100000:
        parser.error("--rows must be in 2..100000")
    print(json.dumps(asyncio.run(run(opts.mathdraw.resolve(strict=True), opts.rows, opts.build_profile)), indent=2))
