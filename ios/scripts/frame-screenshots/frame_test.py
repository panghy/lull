#!/usr/bin/env python3
"""Tests for frame.py. Run: python3 ios/scripts/frame-screenshots/frame_test.py

The raw captures are generated here (a solid RGB PNG at the device's native size), so no screenshot is kept in the repo. Each case
frames one raw and checks the output is exactly the kind's App Store size and an RGB PNG with no alpha (colour type 2). The bytes are
not compared: Chrome versions and font rendering change them. The framing cases skip when headless Chrome is not installed.
"""
import os, pathlib, shutil, struct, sys, tempfile, unittest, zlib

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import frame  # noqa: E402


def write_png(path, w, h, rgb=(40, 30, 20)):
    row = b"\x00" + bytes(rgb) * w
    data = zlib.compress(row * h, 9)
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", data) + chunk(b"IEND", b""))


def chrome():
    for c in [os.environ.get("CHROME"), "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
              shutil.which("google-chrome"), shutil.which("chromium"), shutil.which("chrome")]:
        if c and os.path.exists(c): return c
    return None


class FrameTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_every_kind_and_shot_has_a_caption_and_the_fonts_are_there(self):
        for kind, (_, _, fam) in frame.KINDS.items():
            for shot in range(1, 6):
                w, h, doc = frame.html(kind, shot, os.path.join(self.tmp, "raw.png"))
                self.assertEqual((w, h), frame.KINDS[kind][:2])
                self.assertIn(frame.CAPTIONS[fam][shot][0], doc)
        self.assertTrue((frame.FONTS / "Fraunces.ttf").is_file() and (frame.FONTS / "Inter.ttf").is_file())

    def test_png_info_reads_size_and_colour_type(self):
        p = os.path.join(self.tmp, "raw.png"); write_png(p, 12, 34)
        self.assertEqual(frame.png_info(p), (12, 34, 8, 2))

    def frame_one(self, kind, shot):
        if not chrome(): self.skipTest("headless Chrome not installed")
        W, H, _ = frame.KINDS[kind]
        raw, out = os.path.join(self.tmp, "raw.png"), os.path.join(self.tmp, "framed.png")
        write_png(raw, W, H)
        frame.frame(kind, shot, raw, out, chrome())
        w, h, _, ctype = frame.png_info(out)
        self.assertEqual((w, h), (W, H), "the exact App Store size")
        self.assertEqual(ctype, 2, "RGB with no alpha")

    def test_frames_a_6_9_inch_short_nap_with_its_zoom_callout(self):
        self.frame_one("iphone-6.9", 2)

    def test_frames_a_duo_outer_shot(self):
        self.frame_one("duo-outer", 2)


if __name__ == "__main__":
    unittest.main()
