"""Synthetic PNG matrix tests for check_screenshot_content.nonblank.

Scope and limits, matching the decoder's own docstring: nonblank() is a
capture-readiness guard, not visual approval. These tests exercise its PNG
decoding and refusal behavior on synthetic fixtures only. They do not approve
actual pixels, do not distinguish black crash screens from real content, and
do not harden or change the decoder. Fixtures are produced by the independent
minimal encoder below; expected outcomes come from fixture construction, not
from running the decoder.
"""
import struct
import tempfile
from pathlib import Path
import unittest
import zlib

from check_screenshot_content import nonblank

MAGIC = b'\x89PNG\r\n\x1a\n'
# 100x100 fixtures: the guard inspects rows [height//10, height*9//10),
# i.e. 80 of 100 rows, so the app area holds 8000 pixels and the strict
# 0.5 percent boundary sits at exactly 40 colored pixels.
WIDTH, HEIGHT = 100, 100
APP_AREA_PIXELS = 80 * WIDTH
BOUNDARY = int(APP_AREA_PIXELS * 0.005)  # 40: refused; 41 passes

DARK = (40, 40, 40, 255)
WHITE = (255, 255, 255, 255)


def _chunk(kind, body):
    return (struct.pack('>I', len(body)) + kind + body
            + struct.pack('>I', zlib.crc32(kind + body) & 0xffffffff))


def _paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def encode_png(width, height, pixel, color_type=6, filter_mode=0,
               split_idat=False):
    """Independent fixture encoder; never calls the decoder under test.

    pixel(x, y) returns an (r, g, b) tuple for color_type 2 (RGB) or an
    (r, g, b, a) tuple for color_type 6 (RGBA). filter_mode is one mode for
    every row or a per-row sequence.
    """
    channels = 3 if color_type == 2 else 4
    stride = width * channels
    rows = []
    for y in range(height):
        row = bytearray()
        for x in range(width):
            values = pixel(x, y)
            assert len(values) == channels
            row.extend(values)
        rows.append(row)
    if isinstance(filter_mode, int):
        filter_mode = [filter_mode] * height
    assert len(filter_mode) == height
    payload = bytearray()
    for y in range(height):
        mode = filter_mode[y]
        row = rows[y]
        above = rows[y - 1] if y else bytearray(stride)
        payload.append(mode)
        for i in range(stride):
            a = row[i - channels] if i >= channels else 0
            b = above[i]
            c = above[i - channels] if i >= channels else 0
            if mode == 0:
                predictor = 0
            elif mode == 1:
                predictor = a
            elif mode == 2:
                predictor = b
            elif mode == 3:
                predictor = (a + b) // 2
            elif mode == 4:
                predictor = _paeth(a, b, c)
            else:
                raise ValueError('fixture encoder supports modes 0-4 only')
            payload.append((row[i] - predictor) & 255)
    compressed = zlib.compress(bytes(payload))
    if split_idat:
        half = len(compressed) // 2
        idat = (_chunk(b'IDAT', compressed[:half])
                + _chunk(b'IDAT', compressed[half:]))
    else:
        idat = _chunk(b'IDAT', compressed)
    ihdr = struct.pack('>IIBBBBB', width, height, 8, color_type, 0, 0, 0)
    return MAGIC + _chunk(b'IHDR', ihdr) + idat + _chunk(b'IEND', b'')


def ink_pixel(ink, dark=DARK, light=WHITE):
    return lambda x, y: dark if ink(x, y) else light


def content_pixel(x, y):
    # Varied bytes plus a dark block inside the app area, so Sub/Up/
    # Average/Paeth predictors all see nontrivial left/above/diagonal values.
    if 20 <= x < 80 and 30 <= y < 70:
        return ((x * 7) % 256, (y * 5) % 256, (x + y) % 256, 255)
    return WHITE


def boundary_ink(count):
    # Exactly count dark pixels on one app-area row.
    return lambda x, y: y == 50 and x < count


def write_fixture(data):
    handle = tempfile.NamedTemporaryFile(
        prefix='png-matrix-', suffix='.png', delete=False)
    with handle:
        handle.write(data)
    return Path(handle.name)


class FilterModeTests(unittest.TestCase):
    def test_each_filter_mode_roundtrips_content(self):
        for mode in range(5):
            with self.subTest(filter_mode=mode):
                data = encode_png(WIDTH, HEIGHT, content_pixel,
                                  filter_mode=mode)
                self.assertTrue(nonblank(write_fixture(data)))
        mixed = encode_png(WIDTH, HEIGHT, content_pixel,
                           filter_mode=[y % 5 for y in range(HEIGHT)])
        self.assertTrue(nonblank(write_fixture(mixed)))

    def test_each_filter_mode_roundtrips_boundary_exactly(self):
        # Exactly 40/8000 colored == 0.005; the guard requires strictly
        # more, so a correct decode refuses. One white pixel mis-decoded
        # as dark would flip the outcome.
        for mode in range(5):
            with self.subTest(filter_mode=mode):
                data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(40)),
                                  filter_mode=mode)
                self.assertFalse(nonblank(write_fixture(data)))

    def test_each_filter_mode_roundtrips_boundary_above(self):
        # 41/8000 > 0.005 passes; one dark pixel mis-decoded as white
        # would flip the outcome.
        for mode in range(5):
            with self.subTest(filter_mode=mode):
                data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(41)),
                                  filter_mode=mode)
                self.assertTrue(nonblank(write_fixture(data)))


class ColorTypeTests(unittest.TestCase):
    def test_rgb_content_passes(self):
        pixel = lambda x, y: (40, 40, 40) if 20 <= x < 80 and 30 <= y < 70 \
            else (255, 255, 255)
        data = encode_png(WIDTH, HEIGHT, pixel, color_type=2, filter_mode=4)
        self.assertTrue(nonblank(write_fixture(data)))

    def test_rgba_content_passes(self):
        data = encode_png(WIDTH, HEIGHT, content_pixel, color_type=6,
                          filter_mode=4)
        self.assertTrue(nonblank(write_fixture(data)))

    def test_rgb_white_refused(self):
        data = encode_png(WIDTH, HEIGHT, lambda x, y: (255, 255, 255),
                          color_type=2)
        self.assertFalse(nonblank(write_fixture(data)))

    def test_rgba_white_refused(self):
        data = encode_png(WIDTH, HEIGHT, lambda x, y: WHITE, color_type=6)
        self.assertFalse(nonblank(write_fixture(data)))

    def test_alpha_is_ignored_by_the_guard(self):
        # Documents current behavior only: a fully transparent but dark RGBA
        # pixel still counts as content. Not a judgment that it should.
        pixel = lambda x, y: (40, 40, 40, 0) if 20 <= x < 80 and 30 <= y < 70 \
            else (255, 255, 255, 0)
        data = encode_png(WIDTH, HEIGHT, pixel, color_type=6)
        self.assertTrue(nonblank(write_fixture(data)))

    def test_split_idat_chunks_decode(self):
        data = encode_png(WIDTH, HEIGHT, content_pixel, split_idat=True)
        self.assertTrue(nonblank(write_fixture(data)))


class RefusalTests(unittest.TestCase):
    def test_all_white_refused(self):
        data = encode_png(WIDTH, HEIGHT, lambda x, y: WHITE)
        self.assertFalse(nonblank(write_fixture(data)))

    def test_status_bar_only_ink_refused(self):
        # Ink only in the top strip the guard ignores.
        data = encode_png(WIDTH, HEIGHT, ink_pixel(lambda x, y: y < 10))
        self.assertFalse(nonblank(write_fixture(data)))

    def test_bottom_strip_only_ink_refused(self):
        data = encode_png(WIDTH, HEIGHT, ink_pixel(lambda x, y: y >= 90))
        self.assertFalse(nonblank(write_fixture(data)))

    def test_both_strips_only_ink_refused(self):
        data = encode_png(WIDTH, HEIGHT,
                          ink_pixel(lambda x, y: y < 10 or y >= 90))
        self.assertFalse(nonblank(write_fixture(data)))

    def test_light_gray_app_area_refused(self):
        # min(r, g, b) == 200 is not below 190, so a full but pale app
        # area is not content.
        data = encode_png(WIDTH, HEIGHT, lambda x, y: (200, 200, 200, 255))
        self.assertFalse(nonblank(write_fixture(data)))


class BoundaryTests(unittest.TestCase):
    def test_below_boundary_refused(self):
        data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(39)))
        self.assertFalse(nonblank(write_fixture(data)))

    def test_exactly_at_boundary_refused(self):
        # 40/8000 == 0.005 exactly; the comparison is strictly greater.
        data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(40)))
        self.assertFalse(nonblank(write_fixture(data)))

    def test_just_above_boundary_passes(self):
        data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(41)))
        self.assertTrue(nonblank(write_fixture(data)))

    def test_whiteness_threshold_189_counts_190_does_not(self):
        dark_enough = encode_png(WIDTH, HEIGHT,
                                 lambda x, y: (189, 189, 189, 255))
        too_pale = encode_png(WIDTH, HEIGHT,
                              lambda x, y: (190, 190, 190, 255))
        self.assertTrue(nonblank(write_fixture(dark_enough)))
        self.assertFalse(nonblank(write_fixture(too_pale)))


class MalformedTests(unittest.TestCase):
    def expect_failure(self, data, message):
        with self.assertRaises(ValueError) as caught:
            nonblank(write_fixture(data))
        self.assertEqual(str(caught.exception), message)

    def test_not_png_magic(self):
        self.expect_failure(b'this is not a png at all', 'not PNG')

    def test_empty_file(self):
        self.expect_failure(b'', 'not PNG')

    def test_missing_ihdr(self):
        data = MAGIC + _chunk(b'IDAT', zlib.compress(b'')) + _chunk(b'IEND', b'')
        self.expect_failure(data, 'missing PNG header')

    def test_bit_depth_16_unsupported(self):
        ihdr = struct.pack('>IIBBBBB', 4, 4, 16, 6, 0, 0, 0)
        self.expect_failure(MAGIC + _chunk(b'IHDR', ihdr) + _chunk(b'IEND', b''),
                            'unsupported PNG')

    def test_grayscale_unsupported(self):
        ihdr = struct.pack('>IIBBBBB', 4, 4, 8, 0, 0, 0, 0)
        self.expect_failure(MAGIC + _chunk(b'IHDR', ihdr) + _chunk(b'IEND', b''),
                            'unsupported PNG')

    def test_interlaced_unsupported(self):
        ihdr = struct.pack('>IIBBBBB', 4, 4, 8, 6, 0, 0, 1)
        self.expect_failure(MAGIC + _chunk(b'IHDR', ihdr) + _chunk(b'IEND', b''),
                            'unsupported PNG')

    def test_oversize_unsupported(self):
        # 5001*4000 = 20,004,000 pixels, over the 20,000,000 limit; the
        # guard rejects at the header, before any image data.
        ihdr = struct.pack('>IIBBBBB', 5001, 4000, 8, 6, 0, 0, 0)
        self.expect_failure(MAGIC + _chunk(b'IHDR', ihdr) + _chunk(b'IEND', b''),
                            'unsupported PNG')

    def test_invalid_filter_mode(self):
        # Structurally complete 2x2 RGBA payload, first row uses mode 5.
        payload = bytes([5] + [0] * 8 + [0] + [0] * 8)
        ihdr = struct.pack('>IIBBBBB', 2, 2, 8, 6, 0, 0, 0)
        data = (MAGIC + _chunk(b'IHDR', ihdr)
                + _chunk(b'IDAT', zlib.compress(payload)) + _chunk(b'IEND', b''))
        self.expect_failure(data, 'invalid PNG filter')

    def test_size_mismatch(self):
        # Header declares 10 rows, payload carries 9.
        payload = bytes(([0] + [0] * 8) * 9)
        ihdr = struct.pack('>IIBBBBB', 2, 10, 8, 6, 0, 0, 0)
        data = (MAGIC + _chunk(b'IHDR', ihdr)
                + _chunk(b'IDAT', zlib.compress(payload)) + _chunk(b'IEND', b''))
        self.expect_failure(data, 'PNG size mismatch')


class VacuityGuardTests(unittest.TestCase):
    def test_wrong_expectation_fails(self):
        # Non-vacuity guard: a deliberately wrong expectation must raise
        # AssertionError. If the suite ever stops being able to fail, this
        # test fails instead of passing silently.
        data = encode_png(WIDTH, HEIGHT, ink_pixel(boundary_ink(41)))
        with self.assertRaises(AssertionError):
            self.assertFalse(nonblank(write_fixture(data)))


if __name__ == '__main__':
    unittest.main()
