"""Regression: packaging must reject newer or uninterpretable ELF version requirements."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lib.release_abi import glibc_floor


class ReleaseAbiTests(unittest.TestCase):
    def test_numeric_not_lexicographic(self):
        self.assertEqual(glibc_floor("Name: GLIBC_2.9\nName: GLIBC_2.39"), "2.39")
        self.assertEqual(glibc_floor("Name: GLIBC_2.2.5"), "2.2.5")

    def test_published_binary_regression_and_unknowns(self):
        for report in ["Name: GLIBC_2.39\nName: GLIBC_2.43", "Name: GLIBC_PRIVATE", "",
                       "Name: GLIBC_2.39\nName: GLIBC_future"]:
            with self.subTest(report=report), self.assertRaises(ValueError):
                glibc_floor(report)


if __name__ == "__main__":
    unittest.main()
