"""Check dynamic GNU ELF64/x86-64 inputs before admitting a Linux release candidate."""
import os
from pathlib import Path
import re
import subprocess

# Ubuntu 24.04 x86-64 is the oldest candidate runtime tested by the release workflow.
GLIBC_MAX = (2, 39)
BINARIES = ("mathdraw", "mathdraw-daemon", "mathdraw-cas-worker")


def glibc_floor(report):
    names = set(re.findall(r"\bName:\s+GLIBC_([^\s]+)", report))
    if not names:
        raise ValueError("no GLIBC version needs found")
    versions = []
    for name in sorted(names):
        if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", name):
            raise ValueError(f"unknown GLIBC requirement: {name}")
        versions.append(tuple(int(part) for part in name.split(".")))
    floor = max(versions)
    if floor > GLIBC_MAX:
        raise ValueError(f"needs GLIBC_{'.'.join(map(str, floor))}; release ceiling is {GLIBC_MAX}")
    return ".".join(map(str, floor))


def inspect(binary: Path):
    report = subprocess.check_output(["readelf", "-W", "-h", "-l", "-V", str(binary)],
                                     text=True, env=dict(os.environ, LC_ALL="C"))
    if not (re.search(r"Class:\s+ELF64\b", report) and
            re.search(r"Machine:\s+Advanced Micro Devices X86-64\b", report) and
            "[Requesting program interpreter: /lib64/ld-linux-x86-64.so.2]" in report):
        raise ValueError(f"unexpected ELF platform or interpreter: {binary}")
    return glibc_floor(report)
