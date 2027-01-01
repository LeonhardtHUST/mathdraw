"""Exercise the release's exact optional adapter and recipe paths without a daemon."""
import argparse
import csv
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

from test_mathdraw_mcp import CAPS, Client, TOOL, VERIFY, fixture

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import package_release
from package_release import figure_tools, file_inventory

ROOT = SCRIPTS.parent
FILES = {
    "scripts/mathdraw_mcp": {"__main__.py", "contract.py", "store.py", "worker.py", "README.md"},
    "examples/figure-stream": {"render.py", "decay.csv", "window-field.csv"},
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def load_installer():
    spec = importlib.util.spec_from_file_location("installer", ROOT / "packaging/install.py")
    installer = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(installer)
    return installer


def check_csv(cli, share, job, env):
    sample = share / "examples/figure-stream/decay.csv"
    recipe = sample.with_name("render.py")
    with sample.open(newline="") as f:
        rows = list(csv.DictReader(f))
    binary = b"".join(struct.pack("<dd", float(row["x"]), float(row["y"])) for row in rows)
    for ext in ("svg", "pdf"):
        artifact = job / ("decay." + ext)
        command = [sys.executable, "-I", "-B", recipe, sample, artifact, "--mathdraw", cli,
                   "--x-range", "0", "3", "--y-range", "0", "1", "--x-unit", "s", "--y-unit", "1"]
        result = subprocess.run(command, capture_output=True, text=True, check=True, cwd=job, env=env, timeout=75)
        receipt = json.loads(result.stdout)
        data = artifact.read_bytes()
        assert receipt["inputSha256"] == sha(binary) and receipt["rows"] == len(rows) == 7
        assert receipt["sha256"] == sha(data) and receipt["bytes"] == len(data)
        if ext == "svg":
            assert ElementTree.fromstring(data).tag == "{http://www.w3.org/2000/svg}svg"
        else:
            assert data.startswith(b"%PDF-") and data.rstrip().endswith(b"%%EOF")


def check_nodal_csv(cli, share, job, env):
    sample = share / "examples/figure-stream/window-field.csv"
    recipe = sample.with_name("render.py")
    with sample.open(newline="") as f:
        rows = list(csv.DictReader(f))
    columns = [name + str(i) for i in range(3) for name in ("x", "y", "v")]
    binary = b"".join(struct.pack("<9d", *(float(row[col]) for col in columns)) for row in rows)
    for ext in ("svg", "pdf"):
        artifact = job / ("window-field." + ext)
        command = [sys.executable, "-I", "-B", recipe, sample, artifact, "--mathdraw", cli,
                   "--kind", "triangles2d-vertex-scalar", "--x-range", "0", "6",
                   "--y-range", "0", "4", "--x-unit", "mm", "--y-unit", "mm",
                   "--value-range", "0", "8", "--value-unit", "V"]
        result = subprocess.run(command, capture_output=True, text=True, check=True, cwd=job, env=env, timeout=75)
        receipt = json.loads(result.stdout)
        data = artifact.read_bytes()
        assert receipt["inputSha256"] == sha(binary) and receipt["rows"] == len(rows) == 8
        assert receipt["sha256"] == sha(data) and receipt["bytes"] == len(data)
        if ext == "svg":
            assert ElementTree.fromstring(data).tag == "{http://www.w3.org/2000/svg}svg"
        else:
            assert data.startswith(b"%PDF-") and data.rstrip().endswith(b"%%EOF")


def check_figures(cli, share, root, env):
    cli, share = Path(cli).absolute(), Path(share).absolute()
    assert (share / "docs/dev/FIGURE_STREAM.md").is_file()
    with tempfile.TemporaryDirectory(prefix="figures-", dir=root) as tmp:
        job = Path(tmp)
        check_csv(cli, share, job, env)
        check_nodal_csv(cli, share, job, env)
        (job / "inputs").mkdir()
        client = Client(job, cli, adapter=share / "scripts/mathdraw_mcp", env=env)
        try:
            client.init()
            assert [t["name"] for t in client.req("tools/list")["result"]["tools"]] == [CAPS, TOOL, VERIFY]
            err, caps = client.call(CAPS, {})
            assert not err and caps["protocol"] == "mathdraw.figure-stream", caps
            args = fixture(job, kind="triangles2d-scalar")
            err, receipt = client.call(TOOL, args)
            assert not err and receipt["inputSha256"] == args["figure"]["sha256"], receipt
            data = (job / receipt["artifactPath"]).read_bytes()
            assert sha(data) == receipt["sha256"]
            assert ElementTree.fromstring(data).tag == "{http://www.w3.org/2000/svg}svg"
            err, verified = client.call(VERIFY, {"artifactRef":receipt["artifactRef"], "sha256":receipt["sha256"]})
            assert not err and verified["status"] == "BYTE_IDENTITY_VERIFIED", verified
        finally:
            client.close()
    print("Packaged figure tools: CSV → SVG/PDF and MCP → SVG verified")


class FigureStagingTests(unittest.TestCase):
    def test_explicit_inventory_no_caches_and_installer_refuses_changed_bytes(self):
        installer = load_installer()
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            src = root / "source"
            package = root / "archive"
            for directory, names in FILES.items():
                dest = src / directory
                dest.mkdir(parents=True)
                for name in names:
                    (dest / name).write_bytes((ROOT / directory / name).read_bytes())
                (dest / "untracked.py").write_bytes(b"not part of distribution")
                (dest / "__pycache__").mkdir()
                (dest / "__pycache__/junk.pyc").write_bytes(b"compiled")
            with patch.object(package_release, "ROOT", src):
                figure_tools(package / "share")
            inventory = file_inventory(package)
            expected = {f"share/{dir}/{name}":sha((src / dir / name).read_bytes())
                        for dir, names in FILES.items() for name in names}
            self.assertEqual(inventory, expected)
            roots = {"bin":package / "bin", "share":package / "share"}
            self.assertEqual(set(installer.verify(roots, inventory)), set(expected))
            (roots["share"] / "scripts/mathdraw_mcp/contract.py").write_bytes(b"corrupted")
            with self.assertRaisesRegex(ValueError, "Checksum or path mismatch"):
                installer.verify(roots, inventory)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--share", type=Path, required=True)
    parser.add_argument("--mathdraw", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        (root / "empty-path").mkdir()
        check_figures(args.mathdraw, args.share, root, dict(os.environ, PATH=str(root / "empty-path")))
