"""Tests for plugin/bin/discord-watch. Run: python3 -I -m unittest discover -s tests"""

import glob
import importlib.machinery
import importlib.util
import os
import struct
import unittest
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("discord_watch", os.path.join(HERE, "..", "plugin", "bin", "discord-watch"))
spec = importlib.util.spec_from_loader("discord_watch", loader)
watch = importlib.util.module_from_spec(spec)
loader.exec_module(watch)

DISCORD_IMAGES = sorted(glob.glob(os.path.expanduser("~/.config/discord/app-*/" + watch.IMAGE_DIR)))


def png(width, height, ctype, rows, filter_type=0):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    raw = b"".join(bytes([filter_type]) + row for row in rows)
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, ctype, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw))
            + chunk(b"IEND", b""))


def badge(uri, count, visible=True):
    return {"payload": {"type": "sa{sv}", "data": [uri, {
        "count": {"type": "x", "data": count},
        "count-visible": {"type": "b", "data": visible},
    }]}}


def solid(r, g, b, a=255, n=24 * 24):
    return bytes((r, g, b, a)) * n


class Png(unittest.TestCase):
    def test_rgba(self):
        w, h, data = watch.decode_png(png(2, 1, 6, [bytes((1, 2, 3, 4, 5, 6, 7, 8))]))
        self.assertEqual((w, h, data), (2, 1, bytes((1, 2, 3, 4, 5, 6, 7, 8))))

    def test_grey_alpha(self):
        self.assertEqual(watch.decode_png(png(1, 1, 4, [bytes((200, 9))]))[2], bytes((200, 200, 200, 9)))

    def test_sub_filter(self):
        # Sub: each byte adds the one a pixel to its left.
        _, _, data = watch.decode_png(png(2, 1, 0, [bytes((10, 5))], filter_type=1))
        self.assertEqual(data, bytes((10, 10, 10, 255, 15, 15, 15, 255)))

    def test_rejects_garbage(self):
        self.assertIsNone(watch.decode_png(b"not a png"))
        self.assertIsNone(watch.decode_png(png(1, 1, 6, [b"\0\0"])))  # truncated rows


class Pictures(unittest.TestCase):
    def test_argb(self):
        self.assertEqual(watch.argb_to_rgba(bytes((4, 1, 2, 3))), bytes((1, 2, 3, 4)))

    def test_colour_guesses(self):
        self.assertEqual(watch.by_colour(solid(240, 240, 240)), "plain")
        self.assertEqual(watch.by_colour(solid(0, 0, 0, 0)), "unknown")
        self.assertEqual(watch.by_colour(solid(40, 180, 90)), "speaking")
        ring = solid(40, 180, 90, n=100) + solid(0, 0, 0, 0, n=476)
        self.assertEqual(watch.by_colour(ring), "connected")
        unread = solid(240, 240, 240, n=280) + solid(230, 60, 60, n=60) + solid(0, 0, 0, 0, n=236)
        self.assertEqual(watch.by_colour(unread), "unread")

    def test_nearest_reference_wins(self):
        refs = {"tray": (24, 24, solid(255, 255, 255)), "tray-unread": (24, 24, solid(255, 0, 0))}
        self.assertEqual(watch.classify(24, 24, solid(254, 254, 254), refs), "plain")
        self.assertEqual(watch.classify(24, 24, solid(255, 1, 0), refs), "unread")

    @unittest.skipUnless(DISCORD_IMAGES, "Discord is not installed")
    def test_every_shipped_picture_is_recognised(self):
        refs = {}
        for path in glob.glob(os.path.join(DISCORD_IMAGES[-1], "*.png")):
            name = os.path.basename(path)[:-4]
            if name in watch.STATES:
                with open(path, "rb") as f:
                    refs[name] = watch.decode_png(f.read())
        self.assertEqual(set(refs), set(watch.STATES))
        for name, (w, h, data) in refs.items():
            self.assertEqual(watch.classify(w, h, data, refs), watch.STATES[name], name)
            # The colour guess is only the fallback, but should still not
            # mistake one state for an unrelated one.
            guess = watch.by_colour(data)
            expected = watch.STATES[name]
            self.assertEqual(guess, "muted" if expected == "deafened" else expected, name)


class Badge(unittest.TestCase):
    def test_discord_count(self):
        self.assertEqual(watch.badge_count(badge("application://discord.desktop", 3)), 3)

    def test_hidden_count_is_zero(self):
        self.assertEqual(watch.badge_count(badge("application://discord.desktop", 3, False)), 0)

    def test_other_apps_ignored(self):
        self.assertIsNone(watch.badge_count(badge("application://signal.desktop", 3)))

    def test_bounded(self):
        self.assertEqual(watch.badge_count(badge("application://discord.desktop", 10 ** 12)), watch.MAX_COUNT)
        self.assertEqual(watch.badge_count(badge("application://discord.desktop", -5)), 0)

    def test_malformed(self):
        self.assertIsNone(watch.badge_count({}))
        self.assertIsNone(watch.badge_count({"payload": {"data": ["application://discord.desktop", "x"]}}))
        self.assertIsNone(watch.badge_count({"payload": {"data": ["application://discord.desktop", {"count": 3}]}}))
        self.assertIsNone(watch.badge_count(badge("application://discord.desktop", "<b>3</b>")))
        self.assertIsNone(watch.badge_count(badge("application://discord.desktop", True)))


if __name__ == "__main__":
    unittest.main()
