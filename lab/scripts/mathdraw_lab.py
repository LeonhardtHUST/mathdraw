"""Compile and publish Lab figures using the packages declared by Cabal."""
import argparse
import hashlib
import json
import os
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

from publication_checks import check_output

VALID_TARGET_RE = re.compile(r"^[a-z_][a-zA-Z0-9_']*$")
MODULE_DECL_RE = re.compile(r"^\s*module\s+([A-Z][A-Za-z0-9_.]*)\b")


def repo_root_from_script() -> Path:
    return Path(__file__).resolve().parents[2]


def lab_root_from_script() -> Path:
    return Path(__file__).resolve().parents[1]


def haskell_escape(s: str) -> str:
    return s.replace("\\", "\\\\").replace('"', '\\"')


def detect_module_name(src_text: str):
    in_block = False
    for line in src_text.splitlines():
        s = line.strip()
        if in_block:
            if "-}" in s:
                in_block = False
            continue
        if not s or s.startswith("--"):
            continue
        if s.startswith("{-#"):
            continue
        if s.startswith("{-"):
            if "-}" not in s:
                in_block = True
            continue
        m = MODULE_DECL_RE.match(s)
        if m:
            return m.group(1)
        return None
    return None


def wrap_script_source(src_path: Path, src_text: str) -> str:
    lines = src_text.splitlines(keepends=True)
    if lines and lines[0].startswith("\ufeff"):
        lines[0] = lines[0][1:]
    pragmas = []
    idx = 0
    while idx < len(lines):
        s = lines[idx].strip()
        if s.startswith("{-#") and s.endswith("#-}"):
            pragmas.append(lines[idx])
            idx += 1
        else:
            break
    esc = haskell_escape(str(src_path.resolve()))
    header = "".join(pragmas) + f'module LabUserFigure where\n{{-# LINE {idx + 1} "{esc}" #-}}\n'
    return header + "".join(lines[idx:])


def build_key(repo_root: Path, lab_root: Path) -> str:
    digest = hashlib.sha256()
    compiler = subprocess.check_output(["ghc", "--numeric-version"])
    digest.update(compiler)
    digest.update(os.environ.get("GHC_PACKAGE_PATH", "").encode())
    for root in (repo_root / "haskell", lab_root):
        files = [*root.glob("*.cabal"), *root.glob("cabal.project*"), *(root / "src").rglob("*.hs")]
        for path in sorted(files):
            digest.update(str(path).encode())
            digest.update(path.read_bytes())
    return digest.hexdigest()


def ensure_cabal_lib_built(repo_root: Path, lab_root: Path) -> None:
    stamp = lab_root / ".cache" / ".cabal_lib_stamp"
    stamp.parent.mkdir(parents=True, exist_ok=True)
    key = build_key(repo_root, lab_root)
    if stamp.exists() and stamp.read_text() == key and (lab_root / "dist-newstyle" / "packagedb").exists():
        return
    subprocess.run(["cabal", "build", "lib:mathdraw-lab"], cwd=lab_root, check=True)
    stamp.write_text(key)


def ensure_ghc_pkg_db(repo_root: Path, lab_root: Path) -> Path:
    """Use GHC's bundled Cabal library for both packages, including their visibility rules."""
    db_dir = lab_root / ".ghc-pkg-db"
    package_db = db_dir / "package.db"
    stamp = db_dir / ".built_stamp"
    key = build_key(repo_root, lab_root)
    if stamp.exists() and stamp.read_text() == key and (package_db / "package.cache").exists():
        return db_dir
    db_dir.mkdir(parents=True, exist_ok=True)
    if not package_db.exists():
        subprocess.run(["ghc-pkg", "init", str(package_db)], check=True)
    setup = db_dir / "setup"
    source = db_dir / "Setup.hs"
    write_if_changed(source, "import Distribution.Simple (defaultMain)\nmain :: IO ()\nmain = defaultMain\n")
    subprocess.run(["ghc", "--make", str(source), "-o", str(setup)], check=True, stdout=subprocess.DEVNULL)
    env = os.environ.copy()
    search = env.pop("GHC_PACKAGE_PATH", "").split(os.pathsep)
    db_flags = [f"--package-db={Path(p).resolve()}" for p in reversed(search) if p]
    for root in (repo_root / "haskell", lab_root):
        build = db_dir / root.name
        commands = [
            ["configure", "--user", *db_flags, f"--package-db={package_db}", "--disable-optimization"],
            ["build"],
            ["register", "--inplace"],
        ]
        for args in commands:
            subprocess.run([str(setup), *args, f"--builddir={build}"], cwd=root, env=env,
                           check=True, stdout=subprocess.DEVNULL)
    stamp.write_text(key)
    return db_dir


def compiler(repo_root: Path, lab_root: Path) -> list[str]:
    if shutil.which("cabal"):
        ensure_cabal_lib_built(repo_root, lab_root)
        ghc = ["cabal", "exec", "--", "ghc"]
    else:
        db_dir = ensure_ghc_pkg_db(repo_root, lab_root)
        ghc = ["ghc", "-package-db", str(db_dir / "package.db")]
    return [*ghc, "-package", "mathdraw-lab", "-package", "mathdraw", "-package", "bytestring"]


def resolve_daemon_cmd(repo_root: Path):
    env_bin = os.environ.get("MATHDRAW_DAEMON")
    if env_bin:
        return [env_bin, "--socket"]
    rel_bin = repo_root / "target" / "release" / "mathdraw-daemon"
    if rel_bin.exists():
        return [str(rel_bin), "--socket"]
    md_cli = shutil.which("mathdraw")
    if md_cli:
        return [md_cli, "daemon", "--socket"]
    return None


def can_connect_socket(sock_path: str) -> bool:
    if not os.path.exists(sock_path):
        return False
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.settimeout(0.5)
        s.connect(sock_path)
        return True
    except OSError:
        return False
    finally:
        s.close()


def stop_process(proc):
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def wait_for_daemon(proc, sock):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(f"mathdraw-daemon exited early ({proc.returncode})")
        if can_connect_socket(sock):
            return
        time.sleep(0.05)
    raise RuntimeError("Timed out waiting for mathdraw-daemon")


@contextmanager
def private_daemon(repo_root, profile=None):
    command = resolve_daemon_cmd(repo_root)
    if not command:
        raise RuntimeError("No mathdraw-daemon binary found")
    env = os.environ.copy()
    if profile is not None:
        env["MATHDRAW_PROFILE"] = "1"
    output = subprocess.DEVNULL if profile is None else profile
    with tempfile.TemporaryDirectory(prefix="mdlab-") as directory:
        sock = str(Path(directory) / "daemon.sock")
        proc = subprocess.Popen([*command, sock], env=env, stdout=output, stderr=output)
        try:
            wait_for_daemon(proc, sock)
            yield sock, proc
        finally:
            stop_process(proc)


@contextmanager
def daemon_socket(repo_root):
    explicit = os.environ.get("MATHDRAW_SOCKET")
    default_sock = "/tmp/mathdraw-daemon.sock"
    if explicit:
        if not can_connect_socket(explicit):
            raise RuntimeError(f"Cannot connect to explicit MATHDRAW_SOCKET: {explicit}")
        yield explicit
    elif can_connect_socket(default_sock):
        yield default_sock
    else:
        with private_daemon(repo_root) as (sock, _):
            yield sock


def write_if_changed(path: Path, content: str):
    if path.exists() and path.read_text(encoding="utf-8") == content:
        return
    path.write_text(content, encoding="utf-8")


def snapshot_watch_state(paths):
    state = {}
    for path in paths:
        try:
            state[path] = (path.stat().st_mtime_ns, hashlib.sha256(path.read_bytes()).digest())
        except OSError:
            state[path] = None
    return state


def watch_dependencies(src_path: Path, repo_root: Path, lab_root: Path, previous):
    """Ask the same compiler for the local import graph, only when an input changes."""
    ghc = compiler(repo_root, lab_root)
    with tempfile.TemporaryDirectory(prefix="mdlab-deps-") as tmp:
        deps = Path(tmp) / "dependencies"
        cmd = [*ghc, "-M", "-dep-makefile", str(deps), "-dep-suffix", "",
               "-i" + str(src_path.parent), str(src_path)]
        res = subprocess.run(cmd, cwd=lab_root, capture_output=True, text=True)
        if res.returncode:
            # Preserve the successful graph during incomplete editor saves.
            return set(previous) | {src_path}
        files = (shlex.split(line.partition(" : ")[2]) for line in deps.read_text().splitlines())
        local = {(lab_root / name).resolve() for group in files for name in group
                 if name.endswith((".hs", ".lhs", ".hs-boot", ".lhs-boot"))}
        return local | {src_path}


def output_paths(out_path: Path, both: bool) -> list[Path]:
    if not both:
        return [out_path]
    return [out_path if out_path.suffix.lower() == suffix else out_path.with_suffix(suffix)
            for suffix in (".pdf", ".svg")]


class RecoveryError(OSError):
    """The previous version must remain available for manual recovery."""


def artifact_identity(source, target):
    digest = hashlib.sha256()
    with source.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return {"path": str(target), "bytes": source.stat().st_size, "sha256": digest.hexdigest()}


def publish_outputs(staged, targets, expected_snap=None, artifacts=None):
    """Prepare every file before the first rename. Undo a partially completed publication."""
    backups = {}
    for source, target in zip(staged, targets, strict=True):
        check_output(source)
        if artifacts is not None:
            artifacts.append(artifact_identity(source, target))
        if target.is_symlink() or (target.exists() and not target.is_file()):
            raise ValueError(f"Expected a regular file at {target}")
        if len(targets) > 1 and target.exists():
            backup = source.with_name("previous" + source.suffix)
            os.link(target, backup)
            backups[target] = backup

    if expected_snap is not None and snapshot_watch_state(expected_snap) != expected_snap:
        return False

    published = []
    try:
        for source, target in zip(staged, targets, strict=True):
            os.replace(source, target)
            published.append(target)
    except BaseException:
        try:
            for target in reversed(published):
                restore_output(target, backups.get(target))
        except OSError as exc:
            raise RecoveryError(f"Restoration failed, retained files in {staged[0].parent}") from exc
        raise
    return True


def restore_output(target, backup):
    if backup is None:
        target.unlink(missing_ok=True)
    else:
        os.replace(backup, target)


def render_outputs(exe, targets, env, expected_snap, with_receipt=False):
    if with_receipt and (not expected_snap or None in expected_snap.values()):
        raise ValueError("Cannot identify every tracked input for this publication")
    temp = Path(tempfile.mkdtemp(prefix=".mdlab_", dir=targets[0].parent))
    try:
        staged = [temp / ("result" + p.suffix.lower()) for p in targets]
        if subprocess.run([str(exe), *map(str, staged)], env=env).returncode:
            return False, {}
        artifacts = [] if with_receipt else None
        if not publish_outputs(staged, targets, expected_snap, artifacts):
            return False, {"stale": True}
        if artifacts is None:
            return True, {}
        inputs = [{"path": str(path), "sha256": state[1].hex()}
                  for path, state in sorted(expected_snap.items())]
        return True, {"receipt": {"event": "mathdraw.lab.published", "version": 1,
                                  "tracked_inputs": inputs, "artifacts": artifacts,
                                  "validation": "structure-only"}}
    except RecoveryError:
        temp = None
        raise
    finally:
        if temp is not None:
            shutil.rmtree(temp)


def build_and_render(args, src_path: Path, out_path: Path, repo_root: Path, lab_root: Path,
             shared_sock: str, expected_snap=None):
    t_total0 = time.perf_counter()
    if not src_path.is_file():
        print(f"Source file temporarily missing: {src_path}", file=sys.stderr)
        return False, {}

    src_text = src_path.read_text(encoding="utf-8")
    mod_name = args.explicit_module or detect_module_name(src_text)
    is_script = mod_name is None
    if is_script:
        mod_name = "LabUserFigure"

    use_cabal = shutil.which("cabal") is not None
    opt_flag = "-O1" if getattr(args, "opt_level", "0") == "1" else "-O0"
    key_material = f"{src_path}|{mod_name}|{args.target}|{opt_flag}|{'cabal' if use_cabal else 'ghc'}"
    cache_id = hashlib.sha256(key_material.encode("utf-8")).hexdigest()[:16]
    cache_dir = lab_root / ".cache" / cache_id
    cache_dir.mkdir(parents=True, exist_ok=True)

    if is_script:
        compile_src = cache_dir / "LabUserFigure.hs"
        write_if_changed(compile_src, wrap_script_source(src_path, src_text))
    else:
        compile_src = src_path

    driver_src = cache_dir / "MathDrawDriver.hs"
    driver_code = f"""module MathDrawDriver (main) where

import qualified {mod_name} as User
import MathDraw.Lab.Runner (runFigure)
import System.Environment (getArgs)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [outFile] -> runFigure outFile Nothing User.{args.target}
    [pdfFile, svgFile] -> runFigure pdfFile (Just svgFile) User.{args.target}
    _ -> error "MathDrawDriver expects 1 or 2 output paths"
"""
    write_if_changed(driver_src, driver_code)

    exe_path = cache_dir / "driver"
    obj_dir = cache_dir / "obj"
    obj_dir.mkdir(parents=True, exist_ok=True)

    t_comp0 = time.perf_counter()
    ghc_cmd = [
        *compiler(repo_root, lab_root), "--make", opt_flag, "-main-is", "MathDrawDriver.main",
        "-i" + str(src_path.parent), "-i" + str(cache_dir), "-outputdir", str(obj_dir),
        "-o", str(exe_path), str(compile_src), str(driver_src),
    ]
    res_c = subprocess.run(ghc_cmd, cwd=lab_root)
    compile_ms = (time.perf_counter() - t_comp0) * 1000.0
    if res_c.returncode != 0:
        return False, {"compile_ms": compile_ms}

    t_ren0 = time.perf_counter()
    env = dict(os.environ, MATHDRAW_SOCKET=shared_sock)
    ok, timings = render_outputs(exe_path, output_paths(out_path, args.both), env, expected_snap, args.receipt)
    finished = time.perf_counter()
    timings.update(compile_ms=compile_ms, render_ms=(finished - t_ren0)*1000, total_ms=(finished - t_total0)*1000)
    return ok, timings


def run_once(*args, **kwargs):
    try:
        return build_and_render(*args, **kwargs)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Failed to compile or publish: {error}", file=sys.stderr)
        return False, {}


def invoke_on_render(cmd_str: str, out_path: Path):
    argv = shlex.split(cmd_str)
    if not argv:
        return
    subprocess.run([*argv, str(out_path)], check=False)


def print_receipt(args, src_path, result):
    if args.receipt:
        receipt = dict(result["receipt"], source=str(src_path), target=args.target,
                       input_scope="watched-haskell-files" if args.watch else "entry-file")
        print(json.dumps(receipt, ensure_ascii=True), flush=True)


def on_publish(args, out_path, preview_opened=False):
    if args.on_render:
        invoke_on_render(args.on_render, out_path)
    if args.preview and not preview_opened:
        opener = shutil.which("xdg-open") or shutil.which("open")
        if opener:
            subprocess.Popen([opener, str(out_path)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_watch_loop(args, src_path, out_path, repo_root, lab_root, sock_path):
    stopped = False

    def handle_sig(_signum, _frame):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)
    poll = max(0.02, args.poll_ms / 1000.0)
    debounce = max(0.02, args.debounce_ms / 1000.0)
    preview_opened = False
    last_built = None
    watched = {src_path}
    pending = snapshot_watch_state(watched)
    last_change = time.monotonic() - debounce
    while not stopped:
        current = snapshot_watch_state(watched)
        if current != pending:
            pending = current
            last_change = time.monotonic()
        if pending == last_built or time.monotonic() - last_change < debounce:
            time.sleep(poll)
            continue
        watched = watch_dependencies(src_path, repo_root, lab_root, watched)
        pending = snapshot_watch_state(watched)
        ok, timings = run_once(args, src_path, out_path, repo_root, lab_root, sock_path, pending)
        if timings.get("stale"):
            continue
        last_built = pending
        if not ok:
            print("[watch] build/render failed, watching...", file=sys.stderr, flush=True)
            continue
        print(f"[watch] published {out_path.name} (compile={timings['compile_ms']:.1f}ms, "
              f"render={timings['render_ms']:.1f}ms, total={timings['total_ms']:.1f}ms)", flush=True)
        print_receipt(args, src_path, timings)
        on_publish(args, out_path, preview_opened)
        preview_opened = True


def main():
    parser = argparse.ArgumentParser(description="Compile and render a MathDraw.Lab figure.")
    parser.add_argument("source", help="Path to user .hs figure file")
    parser.add_argument("-o", "--output", help="Output .pdf or .svg path")
    parser.add_argument("--both", action="store_true", help="Export both .pdf and .svg in one session")
    parser.add_argument("--receipt", action="store_true", help="Print a JSON line identifying each successful publication")
    parser.add_argument("--target", default="figure", help="Top-level Figure identifier (default: figure)")
    parser.add_argument("--module", dest="explicit_module", help="Explicit module name override")
    parser.add_argument("--watch", action="store_true", help="Watch source and local .hs files for live rebuilds")
    parser.add_argument("--poll-ms", type=int, default=80, help="Polling interval in ms for --watch")
    parser.add_argument("--debounce-ms", type=int, default=80, help="Debounce window in ms for --watch")
    parser.add_argument("--on-render", help="Command (no shell) invoked with output path after each publish")
    parser.add_argument("--preview", action="store_true", help="Open output once after first successful render")
    parser.add_argument("--opt-level", choices=["0", "1"], default="0", help="GHC optimization level (-O0 or -O1)")
    args = parser.parse_args()

    if not VALID_TARGET_RE.match(args.target):
        print(f"Invalid --target identifier: {args.target}", file=sys.stderr)
        sys.exit(2)

    src_path = Path(args.source).resolve()
    if not src_path.is_file():
        print(f"Source file not found: {src_path}", file=sys.stderr)
        sys.exit(2)

    out_path = Path(args.output).absolute() if args.output else src_path.with_suffix(".pdf")
    if out_path.suffix.lower() not in (".pdf", ".svg"):
        print(f"Unsupported output extension: {out_path.suffix}", file=sys.stderr)
        sys.exit(2)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    repo_root = repo_root_from_script()
    lab_root = lab_root_from_script()

    try:
        with daemon_socket(repo_root) as sock:
            if args.watch:
                return run_watch_loop(args, src_path, out_path, repo_root, lab_root, sock)
            ok, result = run_once(args, src_path, out_path, repo_root, lab_root, sock,
                                  snapshot_watch_state([src_path]))
            if result.get("stale"):
                print("Source changed while rendering; output not published", file=sys.stderr)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
    if not ok:
        sys.exit(1)
    print_receipt(args, src_path, result)
    on_publish(args, out_path)
