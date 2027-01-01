"""Structural checks for MathDraw's own staged outputs, not visual/publication proofs."""
import json
from pathlib import Path
import shutil
import subprocess
from xml.parsers import expat


def check_svg(path: Path):
    parser = expat.ParserCreate(namespace_separator=" ")

    def check_root(name, _attributes):
        if name != "http://www.w3.org/2000/svg svg":
            raise ValueError(f"Not an SVG document: {path}")
        # Continue parsing to EOF, without retaining a DOM of the entire figure.
        parser.StartElementHandler = None

    parser.StartElementHandler = check_root
    try:
        with path.open("rb") as stream:
            parser.ParseFile(stream)
    except expat.ExpatError as error:
        raise ValueError(f"Invalid SVG {path}: {error}") from error


def qpdf_inspect(qpdf, path, *options):
    try:
        result = subprocess.run([qpdf, *options, str(path.absolute())], capture_output=True, timeout=120)
    except subprocess.TimeoutExpired as error:
        raise ValueError(f"PDF structural check timed out: {path}") from error
    # Some page-tree repairs report a diagnostic but exit zero.
    if result.returncode or result.stderr.strip():
        detail = result.stderr.decode(errors="replace").strip() or f"exit {result.returncode}"
        raise ValueError(f"Invalid PDF {path}: {detail}")
    return result.stdout


def check_pdf(path: Path):
    with path.open("rb") as stream:
        if stream.read(5) != b"%PDF-":
            raise ValueError(f"Missing PDF header: {path}")
        stream.seek(max(0, path.stat().st_size - 1024))
        if not stream.read().rstrip().endswith(b"%%EOF"):
            raise ValueError(f"Missing final PDF end marker: {path}")
    qpdf = shutil.which("qpdf")
    if qpdf is None:
        raise ValueError("PDF publication requires qpdf 11+; previous outputs were not replaced")
    qpdf_inspect(qpdf, path, "--check")
    count = int(qpdf_inspect(qpdf, path, "--show-npages"))
    info = json.loads(qpdf_inspect(qpdf, path, "--json=2", "--json-key=pages"))
    pages = info.get("pages", [])
    if count < 1 or count != len(pages):
        raise ValueError(f"Missing pages or inconsistent PDF page count: {path}")
    # Even a blank page from our exporter has a page content stream.
    if any(not page.get("contents") for page in pages):
        raise ValueError(f"Missing PDF page content stream: {path}")


def check_output(path: Path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular staged file at {path}")
    if path.suffix.lower() == ".pdf":
        check_pdf(path)
    elif path.suffix.lower() == ".svg":
        check_svg(path)
    else:
        raise ValueError(f"Unsupported output format: {path.suffix}")
