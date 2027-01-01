"""Executable controls for the read-only inspection interface."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import inspect_artifact as inspector

CLI = Path(__file__).with_name("inspect_artifact.py")


def digest(data):
    return hashlib.sha256(data).hexdigest()


class ArtifactInspection(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.artifact = Path(directory.name) / "figure.svg"
        self.source = Path(directory.name) / "figure.hs"
        self.svg = b'<svg xmlns="http://www.w3.org/2000/svg"><path d="M0 0L1 1"/></svg>'
        self.artifact.write_bytes(self.svg)
        self.source.write_bytes(b"original source")

    def run_cli(self, expected=None):
        return subprocess.run([sys.executable, str(CLI), str(self.artifact),
                               "--sha256", expected or digest(self.svg),
                               "--source", str(self.source), digest(b"original source")],
                              capture_output=True, text=True)

    def test_valid_structure_does_not_assert_semantics(self):
        result = self.run_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        row = json.loads(result.stdout)
        self.assertEqual(row["status"], "STRUCTURE_VALID")
        self.assertTrue(row["declaredSourceIdentitiesVerified"])
        self.assertFalse(row["renderSourceRelationshipVerified"])
        self.assertFalse(row["mathCorrectnessVerified"])
        self.assertFalse(row["visualQualityVerified"])

    def test_stale_artifact_and_stale_source(self):
        changed = self.svg.replace(b"L1 1", b"L2 2")
        self.artifact.write_bytes(changed)
        self.assertEqual(json.loads(self.run_cli().stdout)["status"], "HOLD")
        self.artifact.write_bytes(self.svg)
        self.source.write_bytes(b"changed source")
        self.assertEqual(json.loads(self.run_cli().stdout)["status"], "HOLD")

    def test_exact_hash_does_not_make_truncated_svg_valid(self):
        bad = b"<svg "
        self.artifact.write_bytes(bad)
        result = self.run_cli(digest(bad))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["status"], "HOLD")

    def test_change_during_parser_and_missing_file(self):
        def modify(_path):
            self.artifact.write_bytes(self.svg + b" ")
        with patch.object(inspector, "check_output", side_effect=modify):
            with self.assertRaises(ValueError):
                inspector.inspect_artifact(self.artifact, digest(self.svg), [])
        self.artifact.unlink()
        self.assertNotEqual(self.run_cli().returncode, 0)


if __name__ == "__main__":
    unittest.main()
