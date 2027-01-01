"""Offline tests of the Lab CLI publication gate. Render fixtures stand in for GHC and the daemon."""
from contextlib import nullcontext, redirect_stderr, redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

import mathdraw_lab as cli

ROOT = Path(__file__).resolve().parents[2]
PDF = (ROOT / "assets/p35_samples/atlas_multipage.pdf").read_bytes()
SVG = b'<svg xmlns="http://www.w3.org/2000/svg"><path d="M0 0 L1 1"/></svg>'
COMMAND = ROOT / "lab/scripts/mathdraw-lab"


def one_page_pdf_with_inherited_box(parent_extra=b"", page_extra=b"", extra_objects=()):
    # The aspect and stream are ordinary; only the MediaBox location and indirection are varied.
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Count 1 /Kids [3 0 R] /MediaBox 5 0 R " + parent_extra + b" >>",
            b"<< /Type /Page /Parent 2 0 R /Contents 4 0 R " + page_extra + b" >>",
            b"<< /Length 4 >>\nstream\nq Q\nendstream", b"[0 0 50 30]", *extra_objects]
    body = bytearray(b"%PDF-1.4\n")
    offsets = []
    for n, obj in enumerate(objs, 1):
        offsets.append(len(body))
        body.extend(f"{n} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(body)
    size = len(objs) + 1
    body.extend(f"xref\n0 {size}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        body.extend(f"{offset:010} 00000 n \n".encode())
    body.extend(f"trailer\n<< /Size {size} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    return bytes(body)


class Publication(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.source = self.root / "Figure.hs"
        self.source.write_text("figure = fixture")
        self.pdf, self.svg = self.root / "draft.pdf", self.root / "draft.svg"
        self.pdf.write_bytes(PDF)
        self.svg.write_bytes(SVG)
        self.fixture = self.root / "driver"
        self.fixture.write_text(
            "#!" + sys.executable + "\nfrom pathlib import Path\nimport sys\n"
            "for arg in sys.argv[1:]:\n p = Path(arg)\n"
            " p.write_bytes(Path(__file__).with_suffix(p.suffix).read_bytes())\n"
        )
        self.fixture.chmod(0o700)

    def run_cli(self, pdf, svg, both=True, receipt=False):
        self.fixture.with_suffix(".pdf").write_bytes(pdf)
        self.fixture.with_suffix(".svg").write_bytes(svg)

        def render(args, src, out, repo, lab, sock, expected_snap=None):
            return cli.render_outputs(self.fixture, cli.output_paths(out, args.both), {}, expected_snap, args.receipt)

        argv = [str(COMMAND), str(self.source), "-o", str(self.pdf)] + (["--receipt"] if receipt else [])
        with patch.object(sys, "argv", argv + (["--both"] if both else [])), \
             patch.object(cli, "daemon_socket", return_value=nullcontext("fixture")), \
             patch.object(cli, "build_and_render", side_effect=render), \
             patch.object(cli, "on_publish") as on_publish, \
             redirect_stderr(io.StringIO()) as stderr, redirect_stdout(io.StringIO()) as stdout:
            try:
                runpy.run_path(str(COMMAND), run_name="__main__")
                code = 0
            except SystemExit as exc:
                code = exc.code
        self.stdout = stdout.getvalue()
        return code, on_publish.call_count, stderr.getvalue()

    def test_positive_and_preserve_both_after_bad_second_file(self):
        new_svg = SVG.replace(b"1 1", b"5 5")
        self.assertEqual(self.run_cli(PDF, new_svg), (0, 1, ""))
        self.assertEqual(self.svg.read_bytes(), new_svg)
        changed_pdf = PDF.replace(b"0.85", b"0.80")
        for bad in [b"<svg ", SVG[:-6], SVG + b"x", b'<html>' + SVG + b'</html>',
                    b'<svg xmlns="urn:not-svg"/>']:
            with self.subTest(bad=bad):
                rc, calls, _ = self.run_cli(changed_pdf, bad)
                self.assertEqual((rc, calls), (1, 0))
                self.assertEqual((self.pdf.read_bytes(), self.svg.read_bytes()), (PDF, new_svg))

    def test_receipt_identifies_this_publication_not_last_good_on_failure(self):
        new = SVG.replace(b"1 1", b"5 5")
        self.assertEqual(self.run_cli(PDF, new, receipt=True), (0, 1, ""))
        event = json.loads(self.stdout)
        self.assertEqual((event["event"], event["input_scope"], event["validation"]),
                         ("mathdraw.lab.published", "entry-file", "structure-only"))
        self.assertEqual(event["tracked_inputs"], [{"path": str(self.source),
                         "sha256": hashlib.sha256(self.source.read_bytes()).hexdigest()}])
        self.assertEqual(event["artifacts"], [{"path": str(p), "bytes": len(b), "sha256": hashlib.sha256(b).hexdigest()}
                         for p, b in [(self.pdf, PDF), (self.svg, new)]])
        self.source.write_text("figure = broken")
        self.assertEqual(self.run_cli(PDF, b"<svg ", receipt=True)[:2], (1, 0))
        self.assertEqual(self.stdout, "")
        self.assertEqual(self.svg.read_bytes(), new)

    def test_reject_broken_pdf_and_preserve_previous(self):
        for bad in [b"%PDF-1.7\n", PDF[:-6], PDF + b"junk", PDF.replace(b"xref\n0 7", b"broken!!"),
                    PDF.replace(b"/Kids [3 0 R", b"/Kids [9 0 R"),
                    PDF.replace(b"/Count 2", b"/Count 1"),
                    PDF.replace(b"/MediaBox", b"/NotA_Box"),
                    PDF.replace(b"[0 0 200 120]", b"[0 0 000 120]"),
                    PDF.replace(b"/Contents 4 0 R", b"/Contents 9 0 R")]:
            with self.subTest(size=len(bad), tail=bad[-30:]):
                self.assertNotEqual(bad, PDF)
                rc, calls, _ = self.run_cli(bad, SVG, both=False)
                self.assertEqual((rc, calls), (1, 0))
                self.assertEqual(self.pdf.read_bytes(), PDF)

    def test_source_changed_during_structural_check_is_not_published(self):
        snapshot = cli.snapshot_watch_state([self.source])
        inspect = cli.check_output

        def check_then_edit(path):
            inspect(path)
            if path.suffix == ".svg":
                self.source.write_text("figure = changed")

        self.fixture.with_suffix(".pdf").write_bytes(PDF.replace(b"0.85", b"0.80"))
        self.fixture.with_suffix(".svg").write_bytes(SVG.replace(b"1 1", b"5 5"))
        with patch.object(cli, "check_output", side_effect=check_then_edit):
            self.assertEqual(cli.render_outputs(self.fixture, [self.pdf, self.svg], {}, snapshot),
                             (False, {"stale": True}))
        self.assertEqual((self.pdf.read_bytes(), self.svg.read_bytes()), (PDF, SVG))

    def test_inherited_indirect_page_size(self):
        pdf = one_page_pdf_with_inherited_box()
        self.assertEqual(self.run_cli(pdf, SVG, both=False), (0, 1, ""))
        self.assertEqual(self.pdf.read_bytes(), pdf)

    def test_crop_box_must_leave_a_visible_page(self):
        new_svg = SVG.replace(b"1 1", b"5 5")
        for box in [b"[5 0 5 10]", b"[51 0 61 20]", b"[50 0 60 20]", b"[0 0 20 0]",
                    b"[15 5 5 10]", b"[5 0 20]", b"[5 /Bad 20 30]", b"6 0 R"]:
            for inherited in (False, True):
                with self.subTest(box=box, inherited=inherited):
                    value = b"/CropBox " + box
                    bad = one_page_pdf_with_inherited_box(
                        parent_extra=value if inherited else b"",
                        page_extra=b"" if inherited else value,
                        extra_objects=(b"(not a crop rectangle)",))
                    rc, calls, _ = self.run_cli(bad, new_svg, receipt=True)
                    self.assertEqual((rc, calls), (1, 0))
                    self.assertEqual(self.stdout, "")
                    self.assertEqual((self.pdf.read_bytes(), self.svg.read_bytes()), (PDF, SVG))

    def test_null_crop_box_does_not_hide_invalid_ancestor(self):
        bad = one_page_pdf_with_inherited_box(parent_extra=b"/CropBox [51 0 61 20]", page_extra=b"/CropBox null")
        self.assertEqual(self.run_cli(bad, SVG.replace(b"1 1", b"5 5"), receipt=True)[:2], (1, 0))
        self.assertEqual(self.stdout, "")
        self.assertEqual((self.pdf.read_bytes(), self.svg.read_bytes()), (PDF, SVG))

    def test_inherited_indirect_crop_box_and_page_override(self):
        fixtures = [
            # The crop extends beyond MediaBox but their intersection is a positive 45 x 25 rectangle.
            one_page_pdf_with_inherited_box(parent_extra=b"/CropBox 6 0 R", extra_objects=(b"[5 5 55 35]",)),
            # A page's own CropBox overrides an inherited one.
            one_page_pdf_with_inherited_box(parent_extra=b"/CropBox [60 0 80 20]", page_extra=b"/CropBox [5 5 45 20]"),
            # PDF null is emitted by qpdf as an absent dictionary entry; use MediaBox.
            one_page_pdf_with_inherited_box(page_extra=b"/CropBox null"),
            # Both the box and a numeric member can be indirect objects.
            one_page_pdf_with_inherited_box(parent_extra=b"/CropBox 6 0 R",
                                            extra_objects=(b"[7 0 R 5 45 20]", b"5")),
        ]
        for pdf in fixtures:
            with self.subTest(size=len(pdf)):
                rc, calls, err = self.run_cli(pdf, SVG, both=False, receipt=True)
                self.assertEqual((rc, calls, err), (0, 1, ""))
                self.assertEqual(self.pdf.read_bytes(), pdf)
                self.assertEqual(json.loads(self.stdout)["artifacts"][0]["sha256"], hashlib.sha256(pdf).hexdigest())

    def test_missing_pdf_parser_blocks_pdf_not_svg(self):
        with patch.dict("os.environ", PATH=""):
            rc, calls, err = self.run_cli(PDF, SVG)
            self.assertEqual((rc, calls), (1, 0))
            self.assertIn("qpdf", err)
            cli.check_output(self.svg)
        self.assertEqual((self.pdf.read_bytes(), self.svg.read_bytes()), (PDF, SVG))


if __name__ == "__main__":
    unittest.main()
