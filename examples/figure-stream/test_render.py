"""Exercise the receipt checks independently of the native renderer."""
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock

import render


class RecipeTests(unittest.TestCase):
    def setUp(self):
        self.data = render.ROW.pack(0, 1) + render.ROW.pack(1, 0)
        self.svg = b'<svg xmlns="http://www.w3.org/2000/svg"></svg>'
        self.figure = dict(version=1, kind="polyline2d", format="svg", sizePt=[360, 200],
                           xRange=[0, 1], yRange=[0, 1], xUnit="s", yUnit="1", rows=2,
                           sha256=hashlib.sha256(self.data).hexdigest())
        self.caps = dict(ok=True, protocol="mathdraw.figure-stream", version=1, encoding="f64le",
                         kinds=["polyline2d"], formats=["svg"],
                         limits=dict(maxChunkBytes=16, maxRows=2, maxInputBytes=32, maxOutputBytes=1024))
        self.begin = dict(ok=True, nextSeq=0, rowBytes=16, expectedBytes=32)
        self.chunks = [dict(ok=True, nextSeq=n, receivedBytes=16 * n) for n in (1, 2)]
        self.finish = dict(ok=True, figure=self.figure, rows=2, bytes=len(self.svg),
                           inputSha256=self.figure["sha256"], mediaType="image/svg+xml",
                           sha256=hashlib.sha256(self.svg).hexdigest())

    def reply(self, artifact=None, status=0):
        frames = [self.caps, self.begin, *self.chunks, self.finish]
        replies = b"".join(json.dumps(f).encode() + b"\n" for f in frames)
        proc = Mock(stdout=io.BytesIO(replies + (self.svg if artifact is None else artifact)), stdin=io.BytesIO())
        proc.wait.return_value = status
        return render.exchange(proc, self.data, self.figure)

    def test_two_bounded_chunks(self):
        self.assertEqual(self.reply(), (self.svg, self.finish))

    def test_change_ack(self):
        self.chunks[1]["nextSeq"] = 1
        with self.assertRaisesRegex(ValueError, "Chunk mismatch"):
            self.reply()

    def test_changed_input_or_descriptor_or_media(self):
        for replace in (dict(inputSha256="0" * 64), dict(rows=3), dict(figure={}), dict(mediaType="text/xml")):
            with self.subTest(replace=replace):
                initial = self.finish
                self.finish = {**initial, **replace}
                with self.assertRaisesRegex(ValueError, "identity mismatch"):
                    self.reply()
                self.finish = initial

    def test_boolean_is_not_a_number(self):
        self.chunks[0]["nextSeq"] = True
        with self.assertRaisesRegex(ValueError, "integer"):
            self.reply()
        self.chunks[0]["nextSeq"] = 1
        self.finish["figure"] = {**self.figure, "xRange": [False, True]}
        with self.assertRaisesRegex(ValueError, "identity mismatch"):
            self.reply()

    def test_truncation_extra_and_corruption(self):
        for data in (self.svg[:-1], self.svg + b"!", b"!" * len(self.svg)):
            with self.subTest(data=data), self.assertRaises(ValueError):
                self.reply(data)

    def test_unsuccessful_worker(self):
        with self.assertRaisesRegex(ValueError, "exited unsuccessfully"):
            self.reply(status=2)

    def test_csv_bad_rows(self):
        with tempfile.TemporaryDirectory() as d:
            src = Path(d) / "data.csv"
            for body in ("y,x\n0,1\n1,0\n", "x,y\n0,NaN\n1,0\n", "x,y\n0,1\n"):
                src.write_text(body, encoding="utf-8")
                with self.subTest(body=body), self.assertRaises(ValueError):
                    render.pack_csv(src)


if __name__ == "__main__":
    unittest.main()
