"""Offline regression checks for the qpdf review assembly."""
import base64
import contextlib
import io
import json
from pathlib import Path
import shutil
import subprocess
from types import SimpleNamespace
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from assemble_review import merge
from render_stress import profile_metrics
from lib.animations import check_mug_sizes, selected
from lib.review_pdf import ReviewDocument
from lib.review_sources import GROUPS, _build_source_maps, bookmark_title, entries


class SourceTests(unittest.TestCase):
    def test_animation_selection_and_full_profile(self):
        args = SimpleNamespace(filter="mug")
        rust, = selected(args, True)
        haskell, = selected(args, False)
        self.assertEqual((rust.name, haskell.name), ("rust-mug", "haskell-mug"))
        self.assertEqual(rust.full[:2], (1200, 60))
        self.assertEqual(haskell.full[:2], (1200, 60))
        self.assertEqual(haskell.full_args, ("full",))
        self.assertEqual({job.name for job in selected(SimpleNamespace(filter="Anim.hs"), False)},
                         {"sphere-eversion", "genus-morph", "mandelbrot-mdva-stress", "mandelbrot-ffmpeg-stress"})

    def test_sample_size_reports_excess_and_enforces_each_file(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("haskell-mug", "rust-mug"):
                (root / name).mkdir()
            for ext in ("mdva", "html"):
                (root / "rust-mug" / f"mug.{ext}").write_bytes(bytes(10000))
                (root / "haskell-mug" / f"sample.{ext}").write_bytes(bytes(18000 + 11 * 1024))
            with contextlib.redirect_stdout(io.StringIO()) as report:
                check_mug_sizes(root)
                for ext in ("mdva", "html"):
                    path = root / "haskell-mug" / f"sample.{ext}"
                    with path.open("ab") as out:
                        out.write(b"x")
                    with self.assertRaisesRegex(ValueError, ext):
                        check_mug_sizes(root)
                    path.write_bytes(bytes(1000))
            self.assertIn("11264 B", report.getvalue())

    def test_box_transform_stills_and_six_pages_share_their_sources(self):
        job, = selected(SimpleNamespace(filter="box-transform"), False)
        self.assertEqual(job.sample, (20, 10, 3, 3))
        _, _, _, lab, _, animation = _build_source_maps()
        self.assertEqual(animation[job.name], "anim.BoxTransformAnimation.hs")
        self.assertEqual(sorted(name for name, module in lab.items() if module == "lab.BoxTransformShowcase.hs"),
                         [f"29{i}_box_transform_{s}.pdf" for i, s in zip("abcdef", (
                             "lines", "rdo", "wash", "sketch", "hatch", "animation"))])

    def test_stress_cache_uses_one_peak_snapshot_and_sums_request_costs(self):
        metrics = profile_metrics("""profile entries=1 own_bytes=60 shared_bytes=10 root_pins=1 local_pins=0
profile request_bytes=37 dispatch_us=17
profile entries=3 own_bytes=40 shared_bytes=80 root_pins=2 local_pins=1
profile request_bytes=59 dispatch_us=8
profile entries=3 own_bytes=40 shared_bytes=80 root_pins=2 local_pins=1
profile entries=1 own_bytes=5 shared_bytes=90 root_pins=0 local_pins=0""")
        self.assertEqual((metrics["own_bytes"], metrics["shared_bytes"]), (40, 80))
        self.assertEqual(metrics["cache_peak_bytes"], 120)
        self.assertEqual((metrics["entries"], metrics["root_pins"], metrics["local_pins"]), (3, 2, 1))
        self.assertEqual((metrics["request_bytes"], metrics["dispatch_us"]), (96, 25))

    def test_stress_bookmarks_follow_registered_panels(self):
        maps = _build_source_maps()
        for stem, module in [("18-cylinder-geodesics", "CylinderGeodesicsDemo"),
                             ("23-halvorsen-attractor", "HalvorsenAttractorDemo")]:
            self.assertEqual(bookmark_title("stress", Path(stem + ".pdf"), maps), f"stress.{module}.hs")

    def test_cached_sources_exclude_books_and_order_animation_stages(self):
        args = SimpleNamespace(run=False, filter="", strict=True, stress_dir=None,
                               full=False, figure=None, animations="sample", formula="off")
        with TemporaryDirectory() as tmp, patch("lib.review_sources.REVIEW", Path(tmp)):
            folder = Path(tmp)
            old = folder / "earlier.pdf"
            old.write_bytes(b"old")
            old.with_suffix(".index.tsv").touch()
            source = folder / "one.pdf"
            source.write_bytes(b"input")
            keyframes = folder / "animations/sample/sphere-eversion"
            keyframes.mkdir(parents=True)
            for stage in ("s5", "s35", "s2", "s375"):
                (keyframes / f"frame_{stage}.pdf").write_bytes(b"input")
            result = entries(args, {"demo", "animation"}, folder / "book.pdf")
            self.assertEqual(result[0], (GROUPS["demo"], source, "plain.one"))
            self.assertEqual([p.stem for _, p, _ in result[1:]],
                             ["frame_s2", "frame_s35", "frame_s375", "frame_s5"])
            with self.assertRaisesRegex(ValueError, "overwrite a source"):
                entries(args, {"demo"}, source)


def fixture(path, rotation=0, annot=False):
    page = {"/Type": "/Page", "/Parent": "2 0 R", "/Rotate": rotation,
            "/CropBox": [20, 40, 120, 90], "/Contents": "4 0 R", "/Resources": {}}
    if annot:
        page["/Annots"] = ["5 0 R"]
    objects = {
        "trailer": {"value": {"/Root": "1 0 R", "/Size": 6}},
        "obj:1 0 R": {"value": {"/Type": "/Catalog", "/Pages": "2 0 R"}},
        "obj:2 0 R": {"value": {"/Type": "/Pages", "/Count": 1, "/Kids": ["3 0 R"],
                                "/MediaBox": [10, 20, 150, 200]}},
        "obj:3 0 R": {"value": page},
        "obj:4 0 R": {"stream": {"dict": {}, "data": base64.b64encode(b"20 40 50 25 re f\n").decode()}},
        "obj:5 0 R": {"value": {"/Type": "/Annot", "/Subtype": "/Text", "/Rect": [20, 40, 50, 50]}},
    }
    data = {"qpdf": [{"jsonversion": 2, "pdfversion": "1.5"}, objects]}
    spec = path.with_suffix(".json")
    spec.write_text(json.dumps(data))
    subprocess.run(["qpdf", "--json-input", spec, path], check=True)


@unittest.skipUnless(shutil.which("qpdf"), "needs qpdf JSON v2")
class ReviewTests(unittest.TestCase):
    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        folder = Path(work.name)
        self.first, self.second = folder / "样例.pdf", folder / "second.pdf"
        self.book = folder / "自定义.pdf"
        fixture(self.first)
        fixture(self.second, 90)
        self.output = contextlib.redirect_stdout(io.StringIO())

    def test_multipage_bookmarks_crop_and_rotation(self):
        pair = self.first.with_name("pair.pdf")
        subprocess.run(["qpdf", "--empty", "--pages", self.first, self.second, "--", pair], check=True)
        with self.output:
            merge([("A", pair, "pair"), ("A", self.first, "样例"), ("B", self.second, "second")], self.book, 200, "qpdf")
        doc = ReviewDocument(self.book)
        boxes = [doc.get(page["object"])["/CropBox"] for page in doc.pages]
        self.assertEqual(boxes, [[0, 0, 200, 100], [0, 0, 200, 400]] * 2)
        tree = json.loads(subprocess.check_output(["qpdf", "--json", "--json-key=outlines", self.book]))["outlines"]
        self.assertEqual([(node["title"], node["destpageposfrom1"]) for node in tree], [("A", 1), ("B", 4)])
        self.assertEqual([(c["title"], c["destpageposfrom1"]) for n in tree for c in n["kids"]],
                         [("pair", 1), ("样例", 3), ("second", 4)])
        self.assertIn("3\t1\tA", self.book.with_suffix(".index.tsv").read_text())
        if shutil.which("pdftoppm"):
            self.check_pixels()

    def check_pixels(self):
        for n, path in enumerate((self.first, self.second), 1):
            cmd = ["pdftoppm", "-cropbox", "-singlefile"]
            source = subprocess.check_output([*cmd, "-r", str(144*n), path])
            dest = subprocess.check_output([*cmd, "-r", "72", "-f", str(n), self.book])
            self.assertEqual(source, dest)

    def test_preserve_output_on_failure(self):
        fixture(self.first, annot=True)
        self.book.write_bytes(b"previous")
        with self.assertRaisesRegex(ValueError, "annotations"):
            merge([("A", self.first, "样例")], self.book, 600, "qpdf")
        self.assertEqual(self.book.read_bytes(), b"previous")
        with self.output:
            merge([("A", self.first, "样例")], self.book, None, "qpdf")
        doc = ReviewDocument(self.book)
        self.assertEqual(doc.get(doc.pages[0]["object"])["/CropBox"], [20, 40, 120, 90])


if __name__ == "__main__":
    unittest.main()
