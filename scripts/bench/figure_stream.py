#!/usr/bin/env python3
"""Linux stdlib benchmark for an already-built, trusted mathdraw executable.
Synthetic fixture construction and independent artifact parsing are not timed.
CPU/RSS refer to the individual worker process, not the Python client.
"""

import argparse
import hashlib
import json
import math
import os
import platform
import struct
import subprocess
import time
import xml.etree.ElementTree as ET


def sparse_wave(rows):
    return b"".join(struct.pack("<dd", (i / (rows - 1)) ** 2,
                                math.sin(37 * i / (rows - 1)))
                    for i in range(rows))


def run(binary, rows, chunk, fmt, build_profile):
    if not 2 <= rows <= 100000 or not 16 <= chunk <= 262144 or chunk % 16:
        raise ValueError("need 2..100000 rows, 16..262144 byte aligned chunks")
    payload = sparse_wave(rows)
    src = hashlib.sha256(payload).hexdigest()
    figure = dict(version=1, kind="polyline2d", format=fmt, rows=rows, sha256=src,
                  sizePt=[576, 288], xRange=[0, 1], yRange=[-1, 1], xUnit="s", yUnit="V")

    def exchange(obj, raw=b""):
        p.stdin.write(json.dumps(obj, separators=(",", ":")).encode() + b"\n")
        p.stdin.write(raw)
        p.stdin.flush()
        line = p.stdout.readline(8193)
        assert line.endswith(b"\n") and len(line) <= 8192
        reply = json.loads(line)
        if reply["ok"] is not True:
            raise RuntimeError(reply)
        return reply

    t0 = time.perf_counter()
    with subprocess.Popen([binary, "figure-stream"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as p:
        try:
            ready = exchange({"op": "begin", "figure": figure})
            assert ready["expectedBytes"] == len(payload)
            t1 = time.perf_counter()
            chunks = 0
            for at in range(0, len(payload), chunk):
                data = payload[at:at + chunk]
                reply = exchange({"op": "chunk", "seq": chunks, "bytes": len(data)}, data)
                chunks += 1
                assert reply["nextSeq"] == chunks and reply["receivedBytes"] == at + len(data)
            t2 = time.perf_counter()
            receipt = exchange({"op": "finish"})
            assert receipt["inputSha256"] == src and receipt["figure"] == figure
            assert 0 < receipt["bytes"] <= 16777216
            result = p.stdout.read(receipt["bytes"])
            t3 = time.perf_counter()
            p.stdin.close()
            assert len(result) == receipt["bytes"] and p.stdout.read(1) == b""
            _, status, usage = os.wait4(p.pid, 0)
            p.returncode = os.waitstatus_to_exitcode(status)
        finally:
            if p.returncode is None:
                p.kill()
    assert p.returncode == 0
    assert hashlib.sha256(result).hexdigest() == receipt["sha256"]
    if fmt == "svg":
        assert ET.fromstring(result).tag.endswith("}svg")
    else:
        assert result.startswith(b"%PDF-") and result.rstrip().endswith(b"%%EOF")
    return dict(buildProfile=build_profile, machine=platform.machine(), kernel=platform.release(),
                format=fmt, rows=rows, inputBytes=len(payload), outputBytes=len(result),
                inputSha256=src, outputSha256=receipt["sha256"], chunks=chunks, chunkBytes=chunk,
                startupBeginMs=round((t1-t0)*1000, 3), transferDecodeAckMs=round((t2-t1)*1000, 3),
                finishRenderReadMs=round((t3-t2)*1000, 3), totalMs=round((t3-t0)*1000, 3),
                transferMiBps=round(len(payload)/(t2-t1)/(1024**2), 3),
                childUserMs=round(usage.ru_utime*1000, 3), childSystemMs=round(usage.ru_stime*1000, 3),
                childPeakRssKiB=usage.ru_maxrss)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mathdraw", help="trusted path to the built native CLI")
    parser.add_argument("--rows", type=int, default=100000)
    parser.add_argument("--chunk", type=int, default=262144)
    parser.add_argument("--format", choices=["svg", "pdf"], default="svg")
    parser.add_argument("--build-profile", required=True)
    args = parser.parse_args()
    print(json.dumps(run(args.mathdraw, args.rows, args.chunk, args.format, args.build_profile)))
