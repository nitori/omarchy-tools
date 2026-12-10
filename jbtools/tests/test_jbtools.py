"""Tests for plugin/bin/jbtools. Run: python3 -I -m unittest discover -s tests"""

import importlib.machinery
import importlib.util
import io
import json
import os
import tarfile
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
loader = importlib.machinery.SourceFileLoader("jbtools", str(HERE.parent / "plugin" / "bin" / "jbtools"))
spec = importlib.util.spec_from_loader("jbtools", loader)
jb = importlib.util.module_from_spec(spec)
loader.exec_module(jb)


def product(id):
    return jb.product(id)


class Sandbox(unittest.TestCase):
    """Points every XDG folder at a temporary directory."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        env = {"HOME": str(self.tmp), "XDG_DATA_HOME": str(self.tmp / "data"),
               "XDG_CACHE_HOME": str(self.tmp / "cache"), "XDG_CONFIG_HOME": str(self.tmp / "config")}
        patcher = mock.patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(lambda: __import__("shutil").rmtree(self.tmp, ignore_errors=True))

    def fake_ide(self, id="rustrover", data_dir="RustRover2026.3", launcher="bin/rustrover.sh", extra=None):
        folder = jb.apps_dir() / id
        (folder / "bin").mkdir(parents=True)
        (folder / "bin" / "rustrover.sh").write_text("#!/bin/sh\n")
        info = {"version": "2026.3.1", "buildNumber": "263.1", "dataDirectoryName": data_dir,
                "launch": [{"os": "Linux", "launcherPath": launcher, "startupWmClass": "jetbrains-rustrover",
                            "vmOptionsFilePath": "bin/rustrover64.vmoptions"}]}
        info.update(extra or {})
        (folder / "product-info.json").write_text(json.dumps(info))
        return folder


class Basics(unittest.TestCase):
    def test_keeps_versions_plain(self):
        self.assertEqual(jb.plain("2026.3.1 <b>x</b>"), "2026.3.1 bxb")
        self.assertEqual(jb.plain("2026٣"), "2026")  # no non-ASCII digits
        self.assertEqual(len(jb.plain("1" * 100)), 40)

    def test_trusts_only_jetbrains_downloads(self):
        self.assertTrue(jb.trusted("https://download.jetbrains.com/rustrover/RustRover-2026.3.1.tar.gz"))
        self.assertTrue(jb.trusted("https://download-cdn.jetbrains.com/x.tar.gz"))
        self.assertFalse(jb.trusted("https://download.jetbrains.com.example.org/x.tar.gz"))
        self.assertFalse(jb.trusted("http://download.jetbrains.com/x.tar.gz"))

    def test_lines_like_the_files_are_written(self):
        self.assertEqual(jb.rust_lines("a\r\nb\n"), ["a", "b"])
        self.assertEqual(jb.rust_lines("a\nb"), ["a", "b"])
        self.assertEqual(jb.rust_lines(""), [])
        self.assertEqual(jb.rust_lines("a\x0bb\n"), ["a\x0bb"])


class Feed(unittest.TestCase):
    def release(self, link="https://download.jetbrains.com/rr.tar.gz",
                checksum="https://download.jetbrains.com/rr.tar.gz.sha256"):
        return {"RR": [{"version": "2026.3.2", "build": "263.2", "downloads": {
            "linux": {"link": link, "checksumLink": checksum, "size": 123},
            "linuxARM64": {"link": link, "checksumLink": checksum, "size": 456}}}]}

    def test_reads_the_latest_release(self):
        release = jb.latest(self.release(), product("rustrover"))
        self.assertEqual((release.version, release.build), ("2026.3.2", "263.2"))
        self.assertIn(release.size, (123, 456))

    def test_refuses_downloads_from_elsewhere(self):
        self.assertIsNone(jb.latest(self.release(link="https://evil.example/rr.tar.gz"), product("rustrover")))
        self.assertIsNone(jb.latest(self.release(checksum="http://download.jetbrains.com/x"), product("rustrover")))

    def test_survives_odd_feeds(self):
        for data in (None, [], {"RR": []}, {"RR": [None]}, {"RR": [{"downloads": "x"}]}, {"RR": "x"}):
            self.assertIsNone(jb.latest(data, product("rustrover")))


class Windows(unittest.TestCase):
    def test_picks_the_window_used_last(self):
        clients = [
            {"class": "jetbrains-rustrover", "address": "0xaaa", "focusHistoryID": 4},
            {"class": "jetbrains-rustrover", "address": "0xbbb", "focusHistoryID": 1},
            {"class": "foot", "address": "0xccc", "focusHistoryID": 0},
            {"class": "jetbrains-clion", "address": "nonsense", "focusHistoryID": 0},
        ]
        self.assertEqual(jb.last_used_window(clients, "jetbrains-rustrover"), "0xbbb")
        self.assertIsNone(jb.last_used_window(clients, "jetbrains-clion"))
        self.assertIsNone(jb.last_used_window(clients, "jetbrains-idea"))
        self.assertIsNone(jb.last_used_window(None, "jetbrains-idea"))


class Projects(unittest.TestCase):
    def test_reads_recent_projects(self):
        xml = """<application>
  <component name="RecentProjectsManager">
    <option name="additionalInfo">
      <map>
        <entry key="$USER_HOME$/Sources/a &amp; b">
          <value>
            <RecentProjectMetaInfo frameTitle="a" opened="true" projectWorkspaceId="x">
              <option name="activationTimestamp" value="200" />
              <option name="buildTimestamp" value="999999" />
              <option name="projectOpenTimestamp" value="150" />
            </RecentProjectMetaInfo>
          </value>
        </entry>
        <entry key="$USER_HOME$/PycharmProjects/PyCharmHome">
          <value>
            <RecentProjectMetaInfo frameTitle="PyCharm Home" hidden="true" projectWorkspaceId="y">
              <option name="activationTimestamp" value="300" />
            </RecentProjectMetaInfo>
          </value>
        </entry>
        <entry key="/srv/old">
          <value><RecentProjectMetaInfo><option name="projectOpenTimestamp" value="50" /></RecentProjectMetaInfo></value>
        </entry>
      </map>
    </option>
    <option name="lastOpenedProject" value="$USER_HOME$/Sources/a" />
  </component>
</application>"""
        self.assertEqual(jb.recent_entries(xml), [("$USER_HOME$/Sources/a & b", 200), ("/srv/old", 50)])

    def test_config_folders(self):
        self.assertEqual(jb.config_product("PyCharm2026.3").id, "pycharm")
        self.assertIsNone(jb.config_product("PyCharmCE2024.1"))
        self.assertIsNone(jb.config_product("PyCharm"))
        self.assertEqual(jb.config_product("IntelliJIdea2026.1").id, "idea")


class Clean(unittest.TestCase):
    def test_reads_folder_versions(self):
        pycharm = product("pycharm")
        self.assertEqual(jb.folder_version(pycharm, "PyCharm2026.3"), [2026, 3])
        self.assertIsNone(jb.folder_version(pycharm, "PyCharmCE2024.1"))
        self.assertIsNone(jb.folder_version(pycharm, "RustRover2026.3"))
        self.assertIsNone(jb.folder_version(pycharm, "PyCharm2026."))
        self.assertLess(jb.folder_version(pycharm, "PyCharm2025.12"), jb.folder_version(pycharm, "PyCharm2026.1"))


class CleanFolders(Sandbox):
    def test_old_versions_wait_for_the_new_one_to_start(self):
        self.fake_ide()
        old = jb.xdg("XDG_CACHE_HOME", ".cache") / "JetBrains" / "RustRover2025.3"
        (old / "x").mkdir(parents=True)
        (old / "x" / "f").write_bytes(b"12345")
        newer = jb.xdg("XDG_CACHE_HOME", ".cache") / "JetBrains" / "RustRover2026.3"
        newer.mkdir()

        found = jb.leftovers()
        self.assertEqual([(i["path"].name, i["size"], i["reclaimable"]) for i in found], [("RustRover2025.3", 5, False)])

        (jb.config_dir() / "JetBrains" / "RustRover2026.3").mkdir(parents=True)
        with redirect_stdout(io.StringIO()) as out:
            jb.clean(False)
        self.assertEqual(json.loads(out.getvalue())["freed"], 5)
        self.assertFalse(old.exists())
        self.assertTrue(newer.exists())


class Installed(Sandbox):
    def test_reads_product_info(self):
        self.fake_ide()
        ide = jb.installed("rustrover")
        self.assertEqual((ide.version, ide.build, ide.wm_class), ("2026.3.1", "263.1", "jetbrains-rustrover"))
        self.assertEqual((ide.data_dir, ide.vm_options_file), ("RustRover2026.3", "rustrover64.vmoptions"))

    def test_paths_stay_inside_the_ide(self):
        self.fake_ide(launcher="../../../bin/sh")
        self.assertIsNone(jb.installed("rustrover"))

    def test_unsafe_names_are_dropped(self):
        self.fake_ide(data_dir="../evil")
        self.assertIsNone(jb.installed("rustrover").data_dir)


class Unpack(Sandbox):
    def archive(self, members):
        path = self.tmp / "a.tar.gz"
        with tarfile.open(path, "w:gz") as tar:
            for name, data, kind in members:
                info = tarfile.TarInfo(name)
                if kind == "sym":
                    info.type, info.linkname = tarfile.SYMTYPE, data
                    tar.addfile(info)
                else:
                    info.size = len(data)
                    tar.addfile(info, io.BytesIO(data))
        return path

    def unpack(self, path):
        with redirect_stdout(io.StringIO()):
            jb.unpack("rustrover", path, self.tmp / "into")

    def test_unpacks_into_one_folder(self):
        self.unpack(self.archive([("RustRover/bin/x", b"hi", "file"), ("RustRover/lib", "bin", "sym")]))
        self.assertEqual(jb.single_dir(self.tmp / "into").name, "RustRover")
        self.assertEqual((self.tmp / "into/RustRover/bin/x").read_bytes(), b"hi")

    def test_refuses_escaping_entries(self):
        for members in ([("../escaped", b"x", "file")],
                        [("RustRover/out", "/etc/passwd", "sym")], [("RustRover/up", "../../..", "sym")]):
            with self.subTest(members=members), self.assertRaises(jb.Fail):
                self.unpack(self.archive(members))
        self.assertFalse((self.tmp / "escaped").exists())

    def test_absolute_paths_land_inside(self):
        # Like tar itself, the leading / is dropped rather than followed.
        self.unpack(self.archive([("/jbtools-test-abs", b"x", "file")]))
        self.assertTrue((self.tmp / "into" / "jbtools-test-abs").is_file())
        self.assertFalse(Path("/jbtools-test-abs").exists())

    def test_wants_exactly_one_folder(self):
        self.unpack(self.archive([("A/x", b"", "file"), ("B/x", b"", "file")]))
        with self.assertRaises(jb.Fail):
            jb.single_dir(self.tmp / "into")


class VmOptions(Sandbox):
    def test_same_setting_same_key(self):
        self.assertEqual(jb.key("-Xmx2g"), jb.key("-Xmx8192m"))
        self.assertEqual(jb.key("-XX:+UseZGC"), jb.key("-XX:-UseZGC"))
        self.assertEqual(jb.key("-XX:ReservedCodeCacheSize=512m"), jb.key("-XX:ReservedCodeCacheSize=1g"))
        self.assertEqual(jb.key("-Dawt.toolkit.name=auto"), jb.key("-Dawt.toolkit.name=WLToolkit"))
        self.assertNotEqual(jb.key("-Xmx2g"), jb.key("-Xms2g"))
        self.assertNotEqual(jb.key("-Da=1"), jb.key("-Db=1"))

    def test_reads_the_heap(self):
        self.assertEqual(jb.heap_of(["-Xms256m", "-Xmx4g"]), "4g")
        self.assertEqual(jb.heap_of([]), "")

    def test_waits_for_the_first_start(self):
        self.fake_ide()
        jb.set_heap("default", "4g")
        self.assertEqual(jb.apply("rustrover"), "pending")
        self.assertFalse((jb.config_dir() / "JetBrains" / "RustRover2026.3").exists())

    def test_keeps_the_ides_own_lines(self):
        self.fake_ide()
        settings = jb.config_dir() / "JetBrains" / "RustRover2026.3"
        settings.mkdir(parents=True)
        own = settings / "rustrover64.vmoptions"
        own.write_text("-Dfrom.ide=1\n")

        jb.set_heap("default", "4g")
        jb.set_heap("rustrover", "8G")
        self.assertEqual(jb.apply("rustrover"), "applied")
        self.assertEqual(own.read_text(), f"-Dfrom.ide=1\n{jb.BEGIN}\n-Xmx8g\n{jb.END}\n")

        jb.set_heap("rustrover", "none")
        jb.set_heap("default", "none")
        self.assertEqual(jb.apply("rustrover"), "none")
        self.assertEqual(own.read_text(), "-Dfrom.ide=1\n")

    def test_rejects_bad_sizes(self):
        for size in ("12x", "g", "12345678g", "٣g", "-1g"):
            with self.subTest(size=size), self.assertRaises(jb.Fail):
                jb.set_heap("default", size)


if __name__ == "__main__":
    unittest.main()
