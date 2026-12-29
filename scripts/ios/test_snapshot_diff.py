import tempfile
import unittest
from pathlib import Path

from PIL import Image

from snapshot_diff import compare


class SnapshotDiffTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.reference = self.root / "screen.png"
        self.candidate = self.root / "candidate.png"

    def test_identical_captures_still_require_valid_pixels(self):
        Image.new("RGB", (200, 200)).save(self.reference, compress_level=0)
        data = self.reference.read_bytes()
        self.candidate.write_bytes(data)
        self.assertEqual(compare(self.reference, self.candidate, self.root),
                         {"changed": 0, "total": 40000})
        self.assertFalse((self.root / "screen.diff.png").exists())
        for path in (self.reference, self.candidate):
            path.write_bytes(data[:len(data) // 2])
        with self.assertRaises(OSError):
            compare(self.reference, self.candidate, None)

    def test_same_length_files_can_differ_after_the_first_chunk(self):
        image = Image.new("RGB", (200, 200))
        image.save(self.reference, compress_level=0)
        image.putpixel((199, 199), (0, 1, 0))
        image.save(self.candidate, compress_level=0)
        self.assertEqual(self.reference.stat().st_size, self.candidate.stat().st_size)
        self.assertEqual(compare(self.reference, self.candidate, self.root), {
            "changed": 1, "visible": 0, "total": 40000, "largest": 1,
            "bbox": (199, 199, 200, 200),
        })
        with Image.open(self.root / "screen.diff.png") as diff:
            self.assertEqual(diff.getpixel((199, 199)), (255, 0, 0))
            self.assertEqual(diff.getpixel((0, 0)), (191, 191, 191))

    def test_different_encodings_still_compare_rgb_pixels(self):
        Image.new("RGB", (3, 2), "red").save(self.reference)
        Image.new("RGBA", (3, 2), (255, 0, 0, 10)).save(self.candidate)
        self.assertEqual(compare(self.reference, self.candidate, None),
                         {"changed": 0, "total": 6})
