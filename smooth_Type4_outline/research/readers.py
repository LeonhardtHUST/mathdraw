"""Compare the two island fixtures within each reader and time page rendering in PDFium."""
import argparse
import csv
from pathlib import Path
import subprocess
import tempfile
import time

import numpy as np
from PIL import Image
import pypdfium2 as pdfium


def rasterize(engine, scale, path, render):
    if engine == "PDFium":
        with pdfium.PdfDocument(path) as doc:
            page = doc[0]
            bitmap = page.render(scale=scale)
            return bitmap.to_numpy().copy()
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / "page.png"
        commands = {
            "MuPDF": [render, path, dest, str(scale), "0", "0", "988", "748"],
            "Poppler": ["pdftoppm", "-singlefile", "-png", "-r", str(scale*72), path, dest.with_suffix("")],
            "Ghostscript": ["gs", "-dSAFER", "-dNOPAUSE", "-dBATCH", "-q", "-sDEVICE=png16m",
                            "-dGraphicsAlphaBits=4", f"-r{scale*72}", f"-sOutputFile={dest}", path],
        }
        subprocess.run(commands[engine], check=True)
        return np.array(Image.open(dest))


def pixels(directory, render, dest):
    with dest.open("w") as out:
        writer = csv.writer(out, delimiter="\t", lineterminator="\n")
        writer.writerow(["engine", "scale", "width", "height", "diff_pixels", "max_channel_diff", "gt1_pixels"])
        for engine in ("MuPDF", "Poppler", "Ghostscript", "PDFium"):
            for scale in (0.125, 0.25, 0.333, 0.5, 0.75, 1, 1.3, 2, 3, 4):
                a = rasterize(engine, scale, directory / "spread.pdf", render)
                b = rasterize(engine, scale, directory / "local.pdf", render)
                diff = np.max(np.abs(a.astype(np.int16) - b), axis=-1)
                writer.writerow([engine, scale, a.shape[1], a.shape[0], np.count_nonzero(diff),
                                 diff.max(), np.count_nonzero(diff > 1)])


def times(path):
    start = time.perf_counter()
    with pdfium.PdfDocument(path) as doc:
        page = doc[0]
        width = page.get_width()
        values = [time.perf_counter() - start]
        for w in (988, 1976, 988):
            start = time.perf_counter()
            bitmap = page.render(scale=w / width)
            values.append(time.perf_counter() - start)
            bitmap.close()
    return [round(t * 1000, 3) for t in values]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--render", type=Path, required=True)
    parser.add_argument("--pair", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("samples", nargs="*", metavar="label=file.pdf")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    print("PDFium", pdfium.PDFIUM_INFO, "pypdfium2", pdfium.PYPDFIUM_INFO, flush=True)
    samples = [(name, args.pair / f"{name}.pdf") for name in ("local", "spread")]
    samples.extend(s.split("=", 1) for s in args.samples)
    with (args.out / "pdfium.tsv").open("w") as out:
        writer = csv.writer(out, delimiter="\t", lineterminator="\n")
        writer.writerow(["sample", "round", "open_page_ms", "draw_988_ms", "draw_1976_ms", "again_988_ms"])
        for i in range(5):
            for key, file in (reversed(samples) if i % 2 else samples):
                writer.writerow([key, i+1, *times(file)])
                out.flush()
    pixels(args.pair, args.render, args.out / "pixels.tsv")
