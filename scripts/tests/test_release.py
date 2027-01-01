#!/usr/bin/env python3
"""Exercise the actual distribution in a disposable prefix, outside the checkout."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import pty
import shutil
import sys
import tempfile
import time
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from text_audit.session import CAS_PROTOCOL_VERSION, COLOR, CORE_RPC_VERSION, overlay_layer
from test_release_figures import check_figures


def run(*cmd, code=0, env=None, cwd=None):
    result = subprocess.run(cmd, capture_output=True, text=True, env=env, cwd=cwd, timeout=180)
    if result.returncode != code:
        raise RuntimeError(f"{cmd} returned {result.returncode}\n{result.stdout}\n{result.stderr}")
    return result.stdout


def check_transform_ceiling(request):
    cmds = [dict(op="MoveTo", x=1., y=1.), dict(op="LineTo", x=90., y=1.),
            dict(op="LineTo", x=1., y=90.), dict(op="Close")]
    layer = overlay_layer([dict(fill=COLOR, cmds=cmds)])
    panel = request("Render2DOverlay", viewport_pt=[100., 100.], layer=layer)["diagram"]
    op = dict(kind="Rewrite", select=dict(kind="Form", form="Fill"))

    def start(diagram, budget):
        action = dict(kind="Start", diagram=diagram, operations=[op], budget=budget)
        return request("TransformBox", action=action)

    ceiling = 1 << 20
    for budget, expected in [(None, ceiling), (1, 1), (32 << 20, ceiling), ((1 << 64) - 1, ceiling)]:
        result = start(dict(kind="HCat", items=[panel] * 1500), budget)
        assert result["status"] == "Err", budget
        assert result["error"]["code"] == "TRANSFORM_BUDGET_EXCEEDED", result
        assert f"budget={expected} " in result["error"]["message"], result
    result = start(panel, 32 << 20)
    assert result["status"] == "Items" and len(result["items"]) == 1
    resume = dict(kind="Resume", token=result["token"], step=result["step"], edits=[dict(id=0, edit=dict(kind="Keep"))])
    assert request("TransformBox", action=resume)["status"] == "Done"


def installed_rpc(path, symbolic, check_limit=False):
    import socket
    import struct
    import msgpack

    def request(op, **fields):
        body = msgpack.packb(dict(op=op, **fields), use_bin_type=True)
        stream.sendall(struct.pack(">I", len(body)) + body)
        length, = struct.unpack(">I", incoming.read(4))
        assert 0 < length <= 256 * 1024 * 1024
        return msgpack.unpackb(incoming.read(length), raw=False)

    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(15)
        stream.connect(str(path))
        with stream.makefile("rb") as incoming:
            assert request("RequireProtocol", version=CORE_RPC_VERSION - 1)["error"]["code"] == "PROTOCOL_MISMATCH"
            assert request("RequireProtocol", version=CORE_RPC_VERSION)["status"] == "Ok"
            assert request("BeginScope")["status"] == "Ok"
            if check_limit:
                check_transform_ceiling(request)
            sphere = dict(center=[0., 0., 0.], radius=1., u_segs=24, v_segs=12)
            mesh = request("RegisterPrimitive", spec={"Sphere": sphere})
            assert mesh["status"] == "Handle", mesh
            reg = request(
                "RegionFromPath",
                fill_rule="NonZero",
                cmds=[
                    {"op": "MoveTo", "x": 0.0, "y": 0.0},
                    {"op": "LineTo", "x": 1.0, "y": 0.0},
                    {"op": "LineTo", "x": 1.0, "y": 1.0},
                    {"op": "LineTo", "x": 0.0, "y": 1.0},
                    {"op": "Close"},
                ],
            )
            assert reg["status"] == "Handle", reg
            reg_planar = request("RegisterRegion", region=reg["handle"])
            assert reg_planar["status"] == "Handle", reg_planar
            reg_legacy = request("RegisterRegion", region=reg["handle"], extrusion=None)
            assert reg_legacy["status"] == "Err", reg_legacy
            reg_ext = request(
                "RegisterExtrude",
                region=reg["handle"],
                extrusion=dict(height=1.0, v_segs=1, capped=True),
            )
            assert reg_ext["status"] == "Handle" and reg_ext["handle"] != reg_planar["handle"], reg_ext
            prof = [[1.0, 0.0], [2.0, 0.0], [2.0, 1.0], [1.0, 1.0], [1.0, 0.0]]
            rev_open = request(
                "RegisterRevolve",
                profile_rz=prof,
                angle_range=[0.0, 3.141592653589793],
                u_segs=12,
                opts=dict(clamp_full_turn=True, closed_v=True, cap_ends=False),
            )
            rev_cap = request(
                "RegisterRevolve",
                profile_rz=prof,
                angle_range=[0.0, 3.141592653589793],
                u_segs=12,
                opts=dict(clamp_full_turn=True, closed_v=True, cap_ends=True),
            )
            assert rev_open["status"] == "Handle" and rev_cap["status"] == "Handle"
            assert rev_open["handle"] != rev_cap["handle"], (rev_open, rev_cap)
            assert request("EndScope", transfer=[])["status"] == "Ok"
            args = dict(eq1="x*y", eq2="z", grid_res=8, bbox_min=[-1.] * 3,
                        bbox_max=[1.] * 3, timeout_ms=5000, require_symbolic=True)
            result = request("IntersectSurfaces", **args)
            if symbolic:
                assert result["status"] == "CurveBranches" and result["backend"], result
                assert result["completeness"] in ("exact", "candidates_only")
                assert result["singularities"] == [[0., 0., 0.]]
                assert request("IntersectSurfaces", **args) == result
            else:
                assert result["status"] == "Err", result
                assert result["error"]["code"] == "SSI_SYMBOLIC_UNAVAILABLE", result
                args["require_symbolic"] = False
                result = request("IntersectSurfaces", **args)
                assert result["status"] == "CurveBranches" and result["fallback_reason"], result
                assert result["backend"] is None and result["completeness"] is None
            print("installed RPC", path.name, mesh["handle"], result["backend"], result["completeness"])
            assert request("EndSession")["status"] == "Ok"


def unavailable_rpc(cli, root, env):
    path = root / "no-cas.sock"
    child = subprocess.Popen([cli, "daemon", "--socket", path, "--cas-adapter", "/bin/false"], env=env)
    try:
        for _ in range(100):
            if path.is_socket():
                break
            time.sleep(0.05)
        installed_rpc(path, False)
    finally:
        child.terminate()
        child.wait(timeout=5)
    assert not path.exists()


def check_required_giac(cli, root):
    # Restore the genuine solver path solely inside the selected adapter.
    proxy = root / "working-adapter"
    proxy.write_text('#!/bin/sh\nexport PATH="$REAL_PATH"\nexec "$WORKER"\n')
    proxy.chmod(0o700)
    env = dict(os.environ, PATH=str(root), REAL_PATH=os.environ["PATH"], TERM="xterm",
               WORKER=str(cli.resolve().with_name("mathdraw-cas-worker")))
    env.pop("NO_COLOR", None)
    log = run(cli, "--check", "--cas-adapter", proxy, env=env, code=1)
    assert "[PASS] Symbolic / Adapter" in log and "[FAIL] Symbolic / Giac" in log
    assert "\x1b[" not in log
    # Lazy CAS startup: daemon starts and listens even when Giac is absent from PATH.
    path = root / "no-giac.sock"
    lazy_daemon = subprocess.Popen([cli, "daemon", "--socket", path, "--cas-adapter", proxy], env=env)
    try:
        for _ in range(100):
            if path.exists():
                break
            time.sleep(0.05)
        assert path.is_socket()
        installed_rpc(path, True)
    finally:
        lazy_daemon.terminate()
        lazy_daemon.wait(timeout=5)
    assert not path.exists()
    unavailable_rpc(cli, root, env)
    for no_color in [False, True]:
        if no_color:
            env["NO_COLOR"] = "1"
        master, slave = pty.openpty()
        try:
            result = subprocess.run([cli, "--check", "--profile", "symbolic"], env=env, stdout=slave,
                                    stderr=subprocess.DEVNULL, timeout=20)
            assert result.returncode == 1
            assert (b"\x1b[" in os.read(master, 4096)) != no_color
        finally:
            os.close(master)
            os.close(slave)


def check_quickstart(share, root, env):
    project = root / "quickstart"
    shutil.copytree(share / "template", project)
    shutil.copytree(share / "haskell", project / "mathdraw")
    for target, output in (
        ("quickstart-2d-demo", "quickstart_2d_demo"),
        ("chmutov-surface-demo", "chmutov_surface_demo"),
    ):
        run("cabal", "run", "--offline", f"exe:{target}", cwd=project, env=env)
        pdf = project / "review" / f"{output}.pdf"
        svg = pdf.with_suffix(".svg")
        assert pdf.read_bytes().startswith(b"%PDF-")
        if target=="quickstart-2d-demo":
            assert b"/FontFile2" in pdf.read_bytes() and b"/ToUnicode" in pdf.read_bytes()
        assert ElementTree.parse(svg).getroot().tag == "{http://www.w3.org/2000/svg}svg"


def check_runtime(cli, share, root):
    socket = root / "old.sock"
    assert "--max-transform-mb N" in run(cli, "--help")
    run(cli, "daemon", "--socket", socket, "--max-transform-mb", "0", code=2)
    daemon_env = os.environ.copy()
    daemon_env.pop("MATHDRAW_PROFILE", None)
    log_path = root / "daemon.log"
    with log_path.open("wb") as log:
        daemon = subprocess.Popen([cli, "daemon", "--socket", socket, "--max-transform-mb", "1"],
                                  env=daemon_env, stderr=log)
    try:
        for _ in range(100):
            if socket.exists():
                break
            time.sleep(0.05)
        assert socket.is_socket()
        installed_rpc(socket, True, check_limit=True)
        assert "[CAS]" not in log_path.read_text()
        env = dict(os.environ, MATHDRAW_SOCKET=str(socket), NO_COLOR="1",
                   MATHDRAW_CAS_WORKER=str(cli.resolve().with_name("mathdraw-cas-worker")))
        log = run(cli, "--check", "--strict", "--cas-adapter", share / "cas_adapter.py", env=env)
        print(log)
        assert "10 passed" in log and "\x1b[" not in log and daemon.poll() is None
        check_quickstart(share, root, env)
        run(cli, "daemon", "--socket", socket, env=env, code=1)
        run(cli, "--check", "--color", "invalid", code=2)
        run(cli, "daemon", "--check", code=2)
        # Failing adapter still allows lazy daemon startup; strict health check fails closed.
        bad_sock = root / "bad.sock"
        bad_daemon = subprocess.Popen([cli, "daemon", "--socket", bad_sock, "--cas-adapter", "/bin/false"])
        try:
            for _ in range(100):
                if bad_sock.exists():
                    break
                time.sleep(0.05)
            assert bad_sock.is_socket()
            installed_rpc(bad_sock, True)
        finally:
            bad_daemon.terminate()
            bad_daemon.wait(timeout=5)
        assert not bad_sock.exists()
        broken = root / "typst"
        broken.symlink_to("/bin/false")
        missing = dict(env, PATH=str(root) + os.pathsep + env["PATH"])
        assert "Typesetting /" not in run(cli, "--check", env=missing)
        assert "[FAIL] Typesetting / Typst" in run(cli, "--check", "--strict", env=missing, code=1)
        broken.unlink()
        log = run(cli, "--check", "--cas-adapter", "/bin/false", "--color", "always", env=env, code=1)
        assert "\x1b[31m[FAIL]" in log and "\x1b[32m[PASS]" in log
        log = run(cli, "--check", "--profile", "full", "--color", "always", env=dict(env, PATH=str(root)), code=1)
        assert "[FAIL]" in log and "[PASS]" in log
    finally:
        daemon.terminate()
        daemon.wait(timeout=5)
    assert not socket.exists()


def check_lab_kit(archive, root, manifest, cli, render):
    assert archive.name == manifest["lab_kit"]
    run("tar", "-xzf", archive, cwd=root)
    kit = root / archive.name.removesuffix(".tar.gz")
    assert json.loads((kit / "manifest.json").read_text()) == manifest
    assert (kit / "lab/src/MathDraw/Lab/Picture.hs").is_file()
    env = dict(os.environ, PATH=str(cli.parent) + os.pathsep + os.environ["PATH"])
    assert "--both" in run(kit / "lab/scripts/mathdraw-lab", "--help", cwd=root, env=env)
    assert "--sha256" in run(sys.executable, kit / "lab/scripts/inspect_artifact.py", "--help", cwd=root, env=env)
    assert (kit / "docs/dev/AGENT_ARTIFACTS.md").is_file()
    if render:
        # Never accidentally consume an unrelated daemon at the default Unix socket.
        sock = root / "kit.sock"
        daemon = subprocess.Popen([cli, "daemon", "--socket", sock])
        try:
            for _ in range(100):
                if sock.is_socket():
                    break
                time.sleep(0.05)
            env["MATHDRAW_SOCKET"] = str(sock)
            run(kit / "lab/scripts/mathdraw-lab", kit / "saddle_xy.hs", "--both", "-o", root / "saddle.pdf",
                cwd=root, env=env)
            run("qpdf", "--check", root / "saddle.pdf")
            assert ElementTree.parse(root / "saddle.svg").getroot().tag == "{http://www.w3.org/2000/svg}svg"
        finally:
            daemon.terminate()
            daemon.wait(timeout=5)


def check_package(root, folder, profile, lab_archive):
    prefix = root / "my prefix"
    cmd = [sys.executable, folder / "install.py", "--prefix", prefix]
    version = json.loads((folder / "share/manifest.json").read_text())["version"]
    share = prefix / "share/mathdraw" / version
    cli = prefix / "bin/mathdraw"
    empty = root / "empty-path"
    empty.mkdir()
    without_tools = dict(os.environ, PATH=str(empty))
    # No Giac, GHC, Cabal, LaTeX or Typst. The installed CLI must render real geometry.
    log = run(*cmd, env=without_tools)
    assert "[PASS] Rendering / HLR, PDF, SVG, GLB" in log and "[PASS] Runtime / socket and sessions" in log
    assert "[PASS] Symbolic" not in log and "Giac availability not tested" in log
    check_figures(cli, share, root, without_tools)
    assert "[PASS] Animation" in run(cli, "--check", "--profile", "animation", env=without_tools)
    run(cli, "--check", "--profile", "invalid", code=2)
    run(cli, "--check", "--profile", "core", "--cas-adapter", "/bin/false", code=2)
    for capability in ("symbolic", "typeset", "haskell"):
        run(*cmd, "--activate", version, "--profile", capability, env=without_tools, code=1)
        assert cli.resolve().is_file() and cli.resolve().parent.name == version
    unavailable_rpc(cli, root, without_tools)
    if profile == "full":
        print(run(*cmd, "--activate", version, "--strict"))
        check_runtime(cli, share, root)
        check_required_giac(cli, root)
    manifest = share / "manifest.json"
    original = manifest.read_bytes()
    parsed_manifest = json.loads(original)
    check_lab_kit(lab_archive, root, parsed_manifest, cli, profile == "full")
    assert parsed_manifest["core_rpc"] == CORE_RPC_VERSION
    assert parsed_manifest["cas"] == CAS_PROTOCOL_VERSION
    version_out = run(cli, "--version")
    assert version_out.strip() == f"MathDraw {version} (Core RPC {CORE_RPC_VERSION}, CAS {CAS_PROTOCOL_VERSION})"
    cabal = (share / "haskell/mathdraw.cabal").read_text()
    cabal_version, = [line.split()[1] for line in cabal.splitlines() if line.startswith("version:")]
    assert parsed_manifest["haskell"] == cabal_version
    assert (share / "docs/manual/en/SYMBOLS.md").is_file()
    assert (share / "docs/manual/zh-CN/SYMBOLS.md").is_file()
    try:
        for field in ("cas", "core_rpc"):
            tampered = dict(parsed_manifest)
            tampered[field] = parsed_manifest[field] + 1
            manifest.write_text(json.dumps(tampered))
            assert "incompatible manifest" in run(cli, "--check", code=1)
            run(*cmd, "--activate", version, code=1)
    finally:
        manifest.write_bytes(original)
    previous = cli.readlink()
    cli.unlink()
    cli.symlink_to("../libexec/mathdraw/0.0.0/mathdraw")
    run(*cmd, "--activate", version)
    assert cli.readlink() == previous
    user_file = share / "my-drawing.hs"
    user_file.write_text("keep")
    run(*cmd, "--uninstall", version)
    assert not cli.is_symlink() and user_file.read_text() == "keep"
    user_file.unlink()
    share.rmdir()
    old = prefix / "libexec/mathdraw/0.0.0/mathdraw"
    old.parent.mkdir(parents=True)
    old.write_text("#!/bin/sh\necho old-version\n")
    old.chmod(0o755)
    cli.symlink_to("../libexec/mathdraw/0.0.0/mathdraw")
    run(*cmd, "--profile", "symbolic", env=without_tools, code=1)
    assert run(cli).strip() == "old-version"
    assert not share.exists() and not (prefix / "libexec/mathdraw" / version).exists()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=("core", "full"), default="full",
                        help="release qualification defaults to full; core is for minimal hosts")
    parser.add_argument("--dist", type=Path, default=Path(__file__).resolve().parents[2] / "target/dist")
    args = parser.parse_args()
    dist = args.dist.resolve()
    subprocess.run(["sha256sum", "-c", "SHA256SUMS"], check=True, cwd=dist)
    files = [dist / line.split(maxsplit=1)[1] for line in (dist / "SHA256SUMS").read_text().splitlines()]
    archive, = [path for path in files if path.name.endswith("-linux-x86_64.tar.gz")]
    lab_archive, = [path for path in files if path.name.endswith("-source.tar.gz") and path.name.startswith("mathdraw-lab-")]
    with tempfile.TemporaryDirectory(prefix="md-") as temp:
        root = Path(temp)
        os.chdir(root)
        run("tar", "-xzf", archive)
        check_package(root, root / archive.name.removesuffix(".tar.gz"), args.profile, lab_archive)
    print("Release checks passed")


if __name__ == "__main__":
    main()
