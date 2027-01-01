"""A single trusted mathdraw subprocess with bounded frames and an independent receipt."""
import asyncio
import os
import signal
from contextlib import asynccontextmanager, suppress

from contract import CAPS, CHUNK, CONTROL, HEX, MEDIA, OUTPUT, NODAL, NODAL_DISPLAY, Failure, encode, matches, parse, require, same
from store import digest

def protocol(ok):
    require(ok, "WORKER_PROTOCOL", "Worker returned an invalid or incompatible figure-stream v1 response.")

async def command(proc, header, body=None):
    frame = encode(header) + b"\n"
    protocol(len(frame) <= CONTROL)
    proc.stdin.write(frame)
    if body is not None:
        proc.stdin.write(body)
    await proc.stdin.drain()
    try:
        line = await proc.stdout.readline()
        protocol(line.endswith(b"\n") and len(line) <= CONTROL)
        ack = parse(line)
    except (ValueError, RecursionError) as exc:
        raise Failure("WORKER_PROTOCOL", "Invalid runtime control frame.") from exc
    protocol(isinstance(ack, dict) and type(ack.get("ok")) is bool)
    if not ack["ok"]:
        code = ack.get("error", {})
        code = code.get("code") if isinstance(code, dict) else None
        protocol(matches(code, "[A-Z][A-Z0-9_]{0,39}"))
        raise Failure("WORKER_" + code, "Renderer rejected the request; no artifact published.")
    return ack

async def finish_worker(proc):
    proc.stdin.close()
    protocol(not await proc.stdout.read(1))
    protocol(await proc.wait() == 0)

async def stop_worker(proc):
    if proc.returncode is not None:
        return
    with suppress(ProcessLookupError):
        os.killpg(proc.pid, signal.SIGKILL)
    proc.stdin.close()
    # A paused stdout pipe can otherwise prevent asyncio's subprocess wait from completing.
    while await proc.stdout.read(65536):
        pass
    await proc.wait()

@asynccontextmanager
async def worker(executable):
    proc = await asyncio.create_subprocess_exec(
        executable, "figure-stream", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL, cwd="/", env={"LANG": "C", "PATH": os.defpath},
        limit=CONTROL, start_new_session=True)
    try:
        protocol(same(await command(proc, {"op":"capabilities"}), CAPS))
        yield proc
        await finish_worker(proc)
    finally:
        await stop_worker(proc)

async def capabilities(executable):
    async with worker(executable):
        pass
    return {k:v for k,v in CAPS.items() if k != "ok"} | {
        "rowColumns": {"polyline2d": ["x","y"], "segments2d": ["x0","y0","x1","y1"],
                       "triangles2d-scalar": ["x0","y0","x1","y1","x2","y2","cellValue"],
                       NODAL: ["x0","y0","v0","x1","y1","v1","x2","y2","v2"]},
        "vertexScalarDisplay": NODAL_DISPLAY,
        "input": "owner-staged inputs/<dataRef>.f64le; original ordered rows; no averaging or resampling"}

async def transport(proc, figure, width, data):
    ack = await command(proc, {"op": "begin", "figure": figure})
    protocol(same(ack, {"ok":True, "nextSeq":0, "rowBytes":width, "expectedBytes":len(data)}))
    step = (CHUNK // width) * width
    view = memoryview(data)
    for seq, offset in enumerate(range(0, len(view), step)):
        block = view[offset:offset + step]
        ack = await command(proc, {"op":"chunk", "seq":seq, "bytes":len(block)}, block)
        protocol(same(ack, {"ok":True, "nextSeq":seq + 1, "receivedBytes":offset + len(block)}))
    receipt = await command(proc, {"op":"finish"})
    protocol(type(receipt.get("bytes")) is int and 0 < receipt["bytes"] <= OUTPUT)
    protocol(type(receipt.get("rows")) is int and receipt["rows"] == figure["rows"])
    protocol(receipt.get("inputSha256") == figure["sha256"] and same(receipt.get("figure"), figure))
    protocol(receipt.get("mediaType") == MEDIA[figure["format"]] and matches(receipt.get("sha256"), HEX))
    artifact = await proc.stdout.readexactly(receipt["bytes"])
    require(digest(artifact) == receipt["sha256"], "OUTPUT_HASH_MISMATCH", "Rendered artifact digest mismatch.")
    return artifact

async def render(executable, figure, width, data):
    async with worker(executable) as proc:
        return await transport(proc, figure, width, data)
