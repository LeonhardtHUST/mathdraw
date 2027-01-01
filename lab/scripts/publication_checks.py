"""Structural checks for MathDraw's own staged outputs, not visual/publication proofs."""
import json
import math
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


def pdf_value(value, objects):
    seen = set()
    while isinstance(value, str):
        if value in seen:
            raise ValueError("Cyclic PDF object reference")
        seen.add(value)
        value = objects.get("obj:" + value, {}).get("value")
    return value


def page_box(page, objects):
    # MediaBox is inheritable; a nonempty page tree alone does not establish a page size.
    seen = set()
    while isinstance(page, dict):
        if "/MediaBox" in page:
            return pdf_value(page["/MediaBox"], objects)
        parent = page.get("/Parent")
        if not isinstance(parent, str) or parent in seen:
            break
        seen.add(parent)
        page = pdf_value(parent, objects)
    return None


def check_pdf_page(page, objects, path):
    obj = pdf_value(page["object"], objects)
    box = page_box(obj, objects)
    if not isinstance(box, list) or len(box) != 4:
        raise ValueError(f"Missing PDF MediaBox: {path}")
    coords = [pdf_value(value, objects) for value in box]
    if not all(type(v) in (int, float) and math.isfinite(v) for v in coords):
        raise ValueError(f"Invalid PDF MediaBox: {path}")
    if coords[2] <= coords[0] or coords[3] <= coords[1]:
        raise ValueError(f"Empty or reversed PDF MediaBox: {path}")
    # Even a blank page from our exporter has a page content stream.
    refs = page.get("contents")
    if not refs or any("stream" not in objects.get("obj:" + ref, {}) for ref in refs):
        raise ValueError(f"Missing PDF page content stream: {path}")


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
    info = json.loads(qpdf_inspect(qpdf, path, "--json=2", "--json-key=pages", "--json-key=qpdf",
                                   "--json-stream-data=none"))
    pages = info.get("pages", [])
    if count < 1 or count != len(pages):
        raise ValueError(f"Missing pages or inconsistent PDF page count: {path}")
    objects = info["qpdf"][1]
    for page in pages:
        check_pdf_page(page, objects, path)


def check_output(path: Path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular staged file at {path}")
    if path.suffix.lower() == ".pdf":
        check_pdf(path)
    elif path.suffix.lower() == ".svg":
        check_svg(path)
    else:
        raise ValueError(f"Unsupported output format: {path.suffix}")
