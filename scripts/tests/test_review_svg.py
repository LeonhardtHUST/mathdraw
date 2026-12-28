"""Verify SMIL uses the geometry and local references of its source frames."""

from pathlib import Path
import sys
import tempfile
import unittest
from xml.etree import ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lib.showcase_svg import pack_frames_to_smil_svg


class Frames(unittest.TestCase):
    def test_each_frame_keeps_its_own_paths_references_and_subpath_origins(self):
        frame = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 82.125 50">
        <defs><clipPath id="vp"><rect width="82.125" height="50"/></clipPath></defs>
        <g clip-path="url(#vp)">
        <g id="mesh"><path d="m1 1h1v1z" fill="#112233"/></g><use href="#mesh"/>
        <path fill="none" stroke="#456" d="m1.2345 1v2"/><path fill="none" stroke="#456" d="m4 5v3"/>
        </g></svg>"""
        with tempfile.TemporaryDirectory() as folder:
            src = Path(folder) / "frame.svg"
            src.write_text(frame)
            path = pack_frames_to_smil_svg([src, src], Path(folder) / "animation.svg", 10)
            root = ET.parse(path).getroot()
        self.assertEqual(root.get("viewBox"), "0 0 82.125 50")
        ids = [node.get("id") for node in root.iter() if node.get("id")]
        self.assertEqual(len(ids), len(set(ids)))
        refs = [use.get("href")[1:] for use in root.findall(".//{*}use")]
        self.assertEqual(len(set(refs)), 2)
        self.assertTrue(set(refs) <= set(ids))
        for node in root.findall(".//{*}g[@clip-path]"):
            self.assertIn(node.get("clip-path")[5:-1], ids)
        paths = [p.get("d") for p in root.findall(".//{*}path[@stroke]")]
        self.assertEqual(paths, ["m1.2345 1v2", "m4 5v3"] * 2)
        self.assertEqual(len(root.findall(".//{*}animate")), 2)
