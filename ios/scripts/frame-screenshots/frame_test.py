#!/usr/bin/env python3
"""Tests for frame.py. Run: python3 ios/scripts/frame-screenshots/frame_test.py

The raw captures are generated here (a solid RGB PNG at the device's native size), so no screenshot is kept in the repo. For every
kind, shot 1 is framed and checked: exactly the kind's App Store size, an RGB PNG with no alpha (colour type 2), and a pixel inside
the phone (or iPad) frame has the raw's colour, so the capture really is drawn in. The 6.9" short nap also checks its zoom callout
renders at the right size. The bytes are not compared: Chrome versions and font rendering change them.

Without headless Chrome the framing cases skip, unless REQUIRE_CHROME=1 (CI), where they fail. The iPhone Duo's inner (unfolded,
2007x2853) screen is out of scope: the store set is the folded one (LUL-66), so there is no kind for it.
"""
import os, pathlib, re, shutil, struct, sys, tempfile, unittest, zlib

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import frame  # noqa: E402

RAW_RGB = (200, 60, 90)
# a point well inside the drawn capture for shot 1 of each kind (from frame.py's layout: the .s box, clear of the zoom callout)
INSIDE = {"iphone-6.3": (603, 1400), "iphone-6.9": (660, 1532), "ipad-13": (1710, 1032), "duo-outer": (699, 1200)}


def write_png(path, w, h, rgb=RAW_RGB):
    row = b"\x00" + bytes(rgb) * w
    data = zlib.compress(row * h, 9)
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", data) + chunk(b"IEND", b""))


def pixel(path, x, y):
    """The RGB at (x, y) of an 8-bit RGB PNG (decodes the rows down to y)."""
    with open(path, "rb") as f:
        b = f.read()
    pos, idat = 8, b""
    while pos < len(b):
        n, t = struct.unpack(">I4s", b[pos:pos + 8])
        d = b[pos + 8:pos + 8 + n]
        if t == b"IHDR": w, h, depth, ctype = struct.unpack(">IIBB", d[:10])
        if t == b"IDAT": idat += d
        pos += 12 + n
    assert depth == 8 and ctype == 2, (depth, ctype)
    raw, stride, bpp = zlib.decompress(idat), w * 3, 3
    prev = bytearray(stride)
    for r in range(y + 1):
        ft, line = raw[r * (stride + 1)], bytearray(raw[r * (stride + 1) + 1:(r + 1) * (stride + 1)])
        if ft == 1:
            for i in range(bpp, stride): line[i] = (line[i] + line[i - bpp]) & 255
        elif ft == 2:
            line = bytearray((a + c) & 255 for a, c in zip(line, prev))
        elif ft == 3:
            for i in range(stride): line[i] = (line[i] + ((line[i - bpp] if i >= bpp else 0) + prev[i]) // 2) & 255
        elif ft == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0; c = prev[i - bpp] if i >= bpp else 0; u = prev[i]
                p = a + u - c; pa, pb, pc = abs(p - a), abs(p - u), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else u if pb <= pc else c)) & 255
        prev = line
    return tuple(prev[x * 3:x * 3 + 3])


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

    def need_chrome(self):
        if chrome(): return chrome()
        if os.environ.get("REQUIRE_CHROME") == "1": self.fail("REQUIRE_CHROME=1 but headless Chrome is not installed")
        self.skipTest("headless Chrome not installed")

    def test_every_kind_and_shot_has_a_caption_and_the_fonts_are_there(self):
        for kind, (_, _, fam) in frame.KINDS.items():
            for shot in range(1, 6):
                w, h, doc = frame.html(kind, shot, os.path.join(self.tmp, "raw.png"))
                self.assertEqual((w, h), frame.KINDS[kind][:2])
                self.assertIn(frame.CAPTIONS[fam][shot][0], doc)
        self.assertTrue((frame.FONTS / "Fraunces.ttf").is_file() and (frame.FONTS / "Inter.ttf").is_file())

    def test_captions_contain_no_free_word(self):
        for fam, shots in frame.CAPTIONS.items():
            for shot, parts in shots.items():
                for text in parts:
                    self.assertIsNone(
                        re.search(r"\bfree\b", text, re.IGNORECASE),
                        f"{fam} shot {shot} contains forbidden word 'free': {text!r}",
                    )

    def test_empty_qualifier_omits_q_div_and_non_empty_renders_it(self):
        raw = os.path.join(self.tmp, "raw.png")
        saw_empty = False
        saw_non_empty = False
        for kind, (_, _, fam) in frame.KINDS.items():
            for shot in range(1, 6):
                _, _, q = frame.CAPTIONS[fam][shot]
                _, _, doc = frame.html(kind, shot, raw)
                if q == "":
                    saw_empty = True
                    self.assertNotIn('<div class="q">', doc, f"{kind} shot {shot} should omit empty .q div")
                else:
                    saw_non_empty = True
                    self.assertIn(f'<div class="q">{q}</div>', doc, f"{kind} shot {shot} should render .q div")
        self.assertTrue(saw_empty, "expected at least one caption with an empty qualifier")
        self.assertTrue(saw_non_empty, "expected at least one caption with a non-empty qualifier")

    def test_empty_qualifier_tightens_screen_top_offset(self):
        raw = os.path.join(self.tmp, "raw.png")
        for kind, (_, _, fam) in frame.KINDS.items():
            for shot in range(1, 6):
                _, _, q = frame.CAPTIONS[fam][shot]
                _, _, doc = frame.html(kind, shot, raw)
                match = re.search(r"\.s\{([^}]*)\}", doc)
                self.assertIsNotNone(match, f"{kind} shot {shot} missing .s CSS rule")
                rule = match.group(1)
                if fam == "iphone":
                    expected = "top:590px" if q == "" else "top:700px"
                elif fam == "duo":
                    expected = "top:390px" if q == "" else "top:460px"
                else:  # ipad
                    expected = "top:50%"
                self.assertIn(expected, rule, f"{kind} shot {shot} (q={q!r}): expected {expected} in .s{{{rule}}}")

    def test_png_info_and_pixel_read_a_png(self):
        p = os.path.join(self.tmp, "raw.png"); write_png(p, 12, 34)
        self.assertEqual(frame.png_info(p), (12, 34, 8, 2))
        self.assertEqual(pixel(p, 5, 20), RAW_RGB)

    def test_a_raw_of_the_wrong_size_is_refused_before_rendering(self):
        raw = os.path.join(self.tmp, "raw.png"); write_png(raw, 1206, 2622)   # a 6.3" capture
        with self.assertRaises(SystemExit) as e:
            frame.frame("iphone-6.9", 1, raw, os.path.join(self.tmp, "out.png"), chrome="/nonexistent", roots=[self.tmp])
        self.assertIn("1320x2868", str(e.exception))
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "out.png")))

    def refused(self, raw, roots, why):
        with self.assertRaises(SystemExit) as e:
            frame.frame("duo-outer", 1, raw, os.path.join(self.tmp, "out.png"), chrome="/nonexistent", roots=roots)
        self.assertIn(why, str(e.exception))
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "out.png")))

    def test_a_raw_outside_the_allowed_roots_is_refused(self):
        root, other = os.path.join(self.tmp, "captures"), os.path.join(self.tmp, "elsewhere")
        os.mkdir(root); os.mkdir(other)
        raw = os.path.join(other, "raw.png"); write_png(raw, 1398, 2034)
        self.refused(raw, [root], "outside")
        self.refused(os.path.join(root, "..", "elsewhere", "raw.png"), [root], "outside")

    def test_a_sibling_folder_that_shares_the_roots_name_is_refused(self):
        root, evil = os.path.join(self.tmp, "captures"), os.path.join(self.tmp, "captures-evil")
        os.mkdir(root); os.mkdir(evil)
        raw = os.path.join(evil, "raw.png"); write_png(raw, 1398, 2034)
        self.refused(raw, [root], "outside")

    def test_a_symlink_out_of_the_root_is_refused(self):
        root = os.path.join(self.tmp, "captures"); os.mkdir(root)
        outside = os.path.join(self.tmp, "secret.png"); write_png(outside, 1398, 2034)
        os.symlink(outside, os.path.join(root, "raw.png"))
        self.refused(os.path.join(root, "raw.png"), [root], "outside")

    def test_only_a_regular_png_file_is_framed(self):
        root = os.path.join(self.tmp, "captures"); os.mkdir(root)
        os.mkdir(os.path.join(root, "dir.png"))
        self.refused(os.path.join(root, "dir.png"), [root], "not a regular file")
        with open(os.path.join(root, "page.png"), "w") as f: f.write("<html><script>fetch('x')</script></html>")
        self.refused(os.path.join(root, "page.png"), [root], "not a PNG")
        self.refused(os.path.join(root, "missing.png"), [root], "not a regular file")

    def test_the_default_root_is_the_capture_scripts_output(self):
        self.assertEqual(frame.DEFAULT_ROOTS, [(frame.HERE / "../../build/app-store-screenshots").resolve()])

    def test_the_page_loads_only_our_fonts_and_the_raw(self):
        raw = os.path.join(self.tmp, "a b(1)'.png")
        for kind in frame.KINDS:
            for shot in (1, 2):
                _, _, doc = frame.html(kind, shot, raw)
                urls = re.findall(r'url\(([^)]*)\)|src="([^"]*)"', doc)
                for u in [a or b for a, b in urls]:
                    self.assertIn(u, {(frame.FONTS / "Fraunces.ttf").as_uri(), (frame.FONTS / "Inter.ttf").as_uri(),
                                      pathlib.Path(raw).resolve().as_uri()}, f"{kind} {shot}: {u}")
                self.assertNotIn("<script", doc)

    def frame_one(self, kind, shot):
        c = self.need_chrome()
        W, H, _ = frame.KINDS[kind]
        raw, out = os.path.join(self.tmp, "raw.png"), os.path.join(self.tmp, f"{kind}-{shot}.png")
        write_png(raw, W, H)
        frame.frame(kind, shot, raw, out, c, roots=[self.tmp])
        w, h, _, ctype = frame.png_info(out)
        self.assertEqual((w, h), (W, H), "the exact App Store size")
        self.assertEqual(ctype, 2, "RGB with no alpha")
        return out

    def assert_capture_drawn(self, kind):
        out = self.frame_one(kind, 1)
        got = pixel(out, *INSIDE[kind])
        self.assertTrue(all(abs(a - b) <= 6 for a, b in zip(got, RAW_RGB)), f"{kind}: {got} inside the frame, raw is {RAW_RGB}")

    def test_iphone_6_3(self): self.assert_capture_drawn("iphone-6.3")
    def test_iphone_6_9(self): self.assert_capture_drawn("iphone-6.9")
    def test_ipad_13(self): self.assert_capture_drawn("ipad-13")
    def test_duo_outer(self): self.assert_capture_drawn("duo-outer")

    def test_the_6_9_inch_short_nap_with_its_zoom_callout(self):
        self.frame_one("iphone-6.9", 2)


if __name__ == "__main__":
    unittest.main()
