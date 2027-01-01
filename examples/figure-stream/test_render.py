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
        self.data = render.ROWS[render.POLYLINE].pack(0, 1) + render.ROWS[render.POLYLINE].pack(1, 0)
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

    def test_nodal_csv_layout_and_limits(self):
        import struct
        with tempfile.TemporaryDirectory() as d:
            src = Path(d) / "field.csv"
            values = (0, 0, 298, 1, 0, 300, 0, 1, 299)
            src.write_text(render.HEADERS[render.NODAL] + "\n" + ",".join(map(str, values)) + "\n")
            self.assertEqual(render.pack_csv(src, render.NODAL), struct.pack("<9d", *values))
            with self.assertRaisesRegex(ValueError, "Only polyline2d"):
                render.pack_csv(src, render.NODAL, render.DENSE)
            with self.assertRaisesRegex(ValueError, "Expected header"):
                render.pack_csv(src, "triangles2d-scalar")

    def test_published_field_fixture(self):
        data = render.pack_csv(Path(__file__).with_name("window-field.csv"), render.NODAL)
        faces = list(render.ROWS[render.NODAL].iter_unpack(data))
        self.assertEqual(len(faces), 8)
        area = 0
        for row in faces:
            points = list(zip(row[0::3], row[1::3]))
            for (x, y), voltage in zip(points, row[2::3]):
                self.assertEqual(voltage, x + y / 2)
            # Each face stays entirely on one side of the open square.
            self.assertTrue(max(row[0::3]) <= 2 or min(row[0::3]) >= 4 or
                            max(row[1::3]) <= 1 or min(row[1::3]) >= 3)
            (ax, ay), (bx, by), (cx, cy) = points
            area += abs((bx - ax) * (cy - ay) - (by - ay) * (cx - ax)) / 2
        self.assertEqual(area, 6 * 4 - 2 * 2)

    def test_no_silent_profile_fallback(self):
        f = {**self.figure, "profile": render.DENSE}
        with self.assertRaisesRegex(ValueError, "lacks dense"):
            render.negotiated_limits(self.caps, f)
        dense = {"profile": render.DENSE, "maxRows": 550000, "maxInputBytes": 9000000}
        self.assertEqual(render.negotiated_limits({**self.caps, "densePolyline": dense}, f)[:2],
                         (500000, 8388608))
        self.assertEqual(render.negotiated_limits(self.caps, self.figure)[:2], (2, 32))
        with self.assertRaisesRegex(ValueError, "16-band"):
            render.negotiated_limits(self.caps, {**self.figure, "kind": render.NODAL})

    def test_csv_bad_rows(self):
        with tempfile.TemporaryDirectory() as d:
            src = Path(d) / "data.csv"
            for body in ("y,x\n0,1\n1,0\n", "x,y\n0,NaN\n1,0\n", "x,y\n0,1\n"):
                src.write_text(body, encoding="utf-8")
                with self.subTest(body=body), self.assertRaises(ValueError):
                    render.pack_csv(src)


if __name__ == "__main__":
    unittest.main()
