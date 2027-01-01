#!/usr/bin/env python3
"""Build Linux x86-64 archives and their SHA-256 inventory."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import sys

from lib.release_abi import BINARIES, GLIBC_MAX, inspect


ROOT = Path(__file__).resolve().parents[1]
SOURCE_WEB = "https://github.com/zongpingding/mathdraw"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def archive(folder, dest, name):
    path = dest / (name + ".tar.gz")
    with tarfile.open(path, "w:gz") as tar:
        tar.add(folder, arcname=name)
    return f"{digest(path)}  {path.name}\n"


def licenses(share, packages):
    license_dir = share / "licenses"
    shutil.copytree(ROOT / "packaging/licenses", license_dir)
    shutil.copy2(ROOT / "LICENSE", license_dir / "GPL-3.0-or-later.txt")
    records = ["MathDraw: GPL-3.0-or-later",
               "Liberation Sans 1.07.4: https://github.com/liberationfonts/liberation-1.7-fonts"]
    for pkg in packages:
        if not pkg["source"]:
            continue
        key = f'{pkg["name"]}-{pkg["version"]}'
        records.append(f'{key}  {pkg["license"] or pkg["license_file"]}')
        folder = Path(pkg["manifest_path"]).parent
        for path in folder.iterdir():
            if path.is_file() and path.name.upper().startswith(("LICENSE", "COPYING", "NOTICE", "UNLICENSE")):
                shutil.copy2(path, license_dir / f"{key}-{path.name}")
    (share / "THIRD_PARTY.txt").write_text("\n".join(records) + "\n")


def library(share):
    source = ROOT / "haskell"
    output = share / "haskell"
    shutil.copytree(source / "src", output / "src")
    spec = (source / "mathdraw.cabal").read_text().split("\ntest-suite ", 1)[0]
    spec = spec.replace("license:            GPL-3.0-or-later", "license:            GPL-3.0-or-later\nlicense-file:       LICENSE")
    (output / "mathdraw.cabal").write_text(spec)
    shutil.copy2(ROOT / "LICENSE", output / "LICENSE")
    return re.search(r"(?m)^version:\s+([\d.]+)", spec).group(1)


def lab_kit(kit, share):
    """Ship a writable source tree, not a preinstalled GHC package or mutable system prefix."""
    shutil.copytree(share / "haskell", kit / "haskell")
    out = kit / "lab"
    shutil.copytree(ROOT / "lab/src", out / "src")
    spec = (ROOT / "lab/mathdraw-lab.cabal").read_text().split("\ntest-suite ", 1)[0]
    spec = re.sub(r"(?m)^extra-source-files:.*$", "license-file: LICENSE", spec)
    (out / "mathdraw-lab.cabal").write_text(spec)
    shutil.copy2(ROOT / "lab/cabal.project", out)
    shutil.copy2(ROOT / "LICENSE", out / "LICENSE")
    (out / "scripts").mkdir()
    for name in ("mathdraw-lab", "mathdraw_lab.py", "publication_checks.py", "inspect_artifact.py"):
        shutil.copy2(ROOT / "lab/scripts" / name, out / "scripts")
    (kit / "docs/dev").mkdir(parents=True)
    shutil.copy2(ROOT / "docs/dev/AGENT_ARTIFACTS.md", kit / "docs/dev")
    shutil.copy2(ROOT / "packaging/lab/saddle_xy.hs", kit)
    shutil.copy2(ROOT / "packaging/lab/README.md", kit)
    shutil.copy2(share / "manifest.json", kit / "manifest.json")


def source_url(path):
    target = ROOT / path.partition("#")[0]
    page = "tree" if target.is_dir() else "blob"
    return f"{SOURCE_WEB}/{page}/main/{path}"


def docs(share):
    output = share / "docs"
    output.mkdir()
    shutil.copytree(ROOT / "docs/assets", output / "assets")
    for source in sorted((ROOT / "docs").rglob("*.md")):
        rel = source.relative_to(ROOT / "docs")
        up = "../" * len(rel.parts)
        text = source.read_text(encoding="utf-8")
        # Keep links between shipped docs and assets local. Checkout-only links point to the repository.
        pattern = rf"\]\({re.escape(up)}((?!assets/(?:animations|gallery|mwe)/)[^\s)]+)\)"
        text = re.sub(pattern, lambda m: f"]({source_url(m[1])})", text)
        dest = output / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(text, encoding="utf-8")


def figure_tools(share):
    """Ship only reviewed optional source files; never copy caches or working directories."""
    files = {
        "scripts/mathdraw_mcp": ("__main__.py", "contract.py", "store.py", "worker.py", "README.md"),
        "examples/figure-stream": ("render.py", "decay.csv", "window-field.csv"),
    }
    for directory, names in files.items():
        output = share / directory
        output.mkdir(parents=True)
        for name in names:
            shutil.copy2(ROOT / directory / name, output / name)


def file_inventory(folder):
    return {str(p.relative_to(folder)): digest(p) for base in (folder / "share", folder / "bin")
            for p in sorted(base.rglob("*")) if p.is_file()}


def stage(folder, meta, version):
    share = folder / "share"
    (folder / "bin").mkdir(parents=True)
    template = share / "template"
    shutil.copytree(ROOT / "packaging/template", template)
    # Use the same source as the repository demo targets.
    for filename in ("Quickstart2DDemo.hs", "ChmutovSurfaceDemo.hs"):
        shutil.copy2(ROOT / "examples/plain/haskell" / filename, template)
    shutil.copy2(ROOT / "packaging/install.py", folder)
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    readme = re.sub(r"\]\(((?:review|examples|lab)/[^\s)]+)\)", lambda m: f"]({source_url(m[1])})", readme)
    readme = re.sub(r'href="((?:review|examples|lab)/[^"]+)"', lambda m: f'href="{source_url(m[1])}"', readme)
    (share / "README.md").write_text(readme, encoding="utf-8")
    for asset_dir in (Path("assets/animations"), Path("assets/gallery"), Path("assets/mwe")):
        if (ROOT / asset_dir).is_dir():
            shutil.copytree(ROOT / asset_dir, share / asset_dir)
    shutil.copy2(ROOT / "examples/cas/cas_adapter.py", share)
    docs(share)
    figure_tools(share)
    floors = {}
    for filename in BINARIES:
        binary = Path(meta["target_directory"]) / "release" / filename
        shutil.copy2(binary, folder / "bin")
        floors[filename] = inspect(folder / "bin" / filename)
    hs = library(share)
    if not re.fullmatch(r"\d+\.\d+\.\d+(?:\.\d+)?", hs):
        raise ValueError(f"Invalid Cabal library version {hs!r}")
    licenses(share, meta["packages"])
    ver_out = subprocess.check_output([str(folder / "bin/mathdraw"), "--version"], text=True).strip()
    m = re.search(r"Core RPC (\d+), CAS (\d+)", ver_out)
    if not m:
        raise ValueError(f"Could not parse protocol versions from mathdraw --version: {ver_out!r}")
    manifest = dict(version=version, haskell=hs, core_rpc=int(m.group(1)), cas=int(m.group(2)), platform="linux-x86_64",
                    lab_kit=f"mathdraw-lab-{version}-source.tar.gz",
                    glibc_baseline=".".join(map(str, GLIBC_MAX)), glibc_required=floors)
    (share / "manifest.json").write_text(json.dumps(manifest, indent=2))
    inventory = file_inventory(folder)
    (folder / "files.json").write_text(json.dumps(inventory, indent=2))
    return hs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "target/dist")
    args = parser.parse_args()
    if (platform.system(), platform.machine()) != ("Linux", "x86_64"):
        parser.error("only Linux x86-64 is supported")
    os.chdir(ROOT)
    subprocess.run(["cargo", "build", "--release", "--workspace", "--locked"], check=True)
    meta = json.loads(subprocess.check_output(["cargo", "metadata", "--locked", "--offline",
                      "--format-version", "1", "--filter-platform", "x86_64-unknown-linux-gnu"]))
    version = next(p["version"] for p in meta["packages"] if p["name"] == "mathdraw-daemon")
    dest = args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp) / "release"
        hs = stage(folder, meta, version)
        # Exercise the exact staged bytes before producing any distribution archive.
        subprocess.run([sys.executable, folder / "install.py", "--prefix", Path(temp) / "probe",
                        "--profile", "core"], cwd=temp, check=True)
        kit = Path(temp) / "lab-kit"
        lab_kit(kit, folder / "share")
        sums = archive(folder, dest, f"mathdraw-{version}-linux-x86_64")
        sums += archive(folder / "share/haskell", dest, f"mathdraw-{hs}")
        sums += archive(kit, dest, f"mathdraw-lab-{version}-source")
        (dest / "SHA256SUMS").write_text(sums)
        print(dest, sums, sep="\n")


if __name__ == "__main__":
    main()
