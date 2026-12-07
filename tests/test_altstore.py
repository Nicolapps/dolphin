"""Tests for scripts/altstore.py, which writes the AltStore sources (docs/altstore.md), with a
made-up IPA and a made-up alternative distribution package. No network.
"""

from __future__ import annotations

import importlib.util
import io
import json
import pathlib
import plistlib
import tempfile
import unittest
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("altstore", ROOT / "scripts" / "altstore.py")
altstore = importlib.util.module_from_spec(spec)
spec.loader.exec_module(altstore)

BUNDLE_ID = "dev.ettlin.nicolas.dolphin"
BASE = "https://example.com/releases/download/altstore"


def make_ipa(path: pathlib.Path, build: str, bundle_id: str = BUNDLE_ID) -> None:
    app = {"CFBundleIdentifier": bundle_id, "CFBundleShortVersionString": "1.0", "CFBundleVersion": build,
           "MinimumOSVersion": "26.0"}
    extension = {"CFBundleIdentifier": f"{bundle_id}.share",
                 "NSPhotoLibraryAddUsageDescription": "Saves videos to Photos."}
    with zipfile.ZipFile(path, "w") as ipa:
        ipa.writestr("Payload/Dolphin.app/Info.plist", plistlib.dumps(app, fmt=plistlib.FMT_BINARY))
        ipa.writestr("Payload/Dolphin.app/Dolphin", b"binary")
        ipa.writestr("Payload/Dolphin.app/PlugIns/DolphinShare.appex/Info.plist", plistlib.dumps(extension))


class ScriptTestCase(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = pathlib.Path(directory.name)

    def run_script(self, *argv):
        self.assertEqual(altstore.main([str(a) for a in argv]), 0)

    def read(self, name):
        return json.loads((self.dir / name).read_text())


class ClassicSourceTests(ScriptTestCase):
    def add(self, build, previous=None):
        ipa = self.dir / f"Dolphin-{build}.ipa"
        make_ipa(ipa, build)
        args = ["classic", "--ipa", ipa, "--download-url", f"https://example.com/{build}/Dolphin.ipa",
                "--base-url", BASE + "/", "--out", self.dir / "altstore.json"]
        if previous:
            args += ["--previous", previous]
        self.run_script(*args)
        return self.read("altstore.json")

    def test_first_version(self):
        source = self.add("100")
        self.assertEqual(source["iconURL"], f"{BASE}/icon.png")
        app = source["apps"][0]
        self.assertEqual(app["bundleIdentifier"], BUNDLE_ID)
        self.assertNotIn("marketplaceID", app)
        [version] = app["versions"]
        self.assertEqual((version["version"], version["buildVersion"]), ("1.0", "100"))
        self.assertEqual(version["downloadURL"], "https://example.com/100/Dolphin.ipa")
        self.assertEqual(version["minOSVersion"], "26.0")
        self.assertEqual(version["size"], (self.dir / "Dolphin-100.ipa").stat().st_size)
        self.assertEqual(len(version["sha256"]), 64)
        # AltStore refuses an app whose permissions the source doesn't list.
        self.assertEqual(app["appPermissions"]["entitlements"], ["com.apple.security.application-groups"])
        self.assertEqual(app["appPermissions"]["privacy"],
                         {"NSPhotoLibraryAddUsageDescription": "Saves videos to Photos."})

    def test_new_versions_come_first_and_old_ones_are_dropped(self):
        previous = None
        for build in range(1, altstore.KEPT_VERSIONS + 3):
            self.add(str(build), previous)
            previous = self.dir / "previous.json"
            previous.write_text((self.dir / "altstore.json").read_text())
        builds = [v["buildVersion"] for v in self.read("altstore.json")["apps"][0]["versions"]]
        self.assertEqual(builds, [str(b) for b in range(altstore.KEPT_VERSIONS + 2, 2, -1)])

    def test_the_same_build_again_replaces_its_entry(self):
        self.add("7")
        previous = self.dir / "previous.json"
        previous.write_text((self.dir / "altstore.json").read_text())
        source = self.add("7", previous)
        self.assertEqual(len(source["apps"][0]["versions"]), 1)

    def test_refuses_another_app(self):
        ipa = self.dir / "Other.ipa"
        make_ipa(ipa, "1", bundle_id="com.example.other")
        status = altstore.main(["classic", "--ipa", str(ipa), "--download-url", "https://example.com/x.ipa",
                                "--base-url", BASE, "--out", str(self.dir / "out.json")])
        self.assertEqual(status, 1)


class PalSourceTests(ScriptTestCase):
    def make_adp(self, build="120", apple_id="6700000000"):
        adp = self.dir / "adp"
        (adp / "variant").mkdir(parents=True)
        (adp / "delta").mkdir()
        manifest = {"bundleId": BUNDLE_ID, "appleItemId": apple_id, "shortVersionString": "1.1",
                    "bundleVersion": build, "minimumSystemVersions": {"ios": "26.0"},
                    "variants": [{"assetPath": "variant/aaaa.ipa"}, {"assetPath": "variant/bbbb.ipa"}],
                    "deltas": [{"assetPath": "delta/cccc.ipa"}]}
        (adp / "manifest.json").write_text(json.dumps(manifest))
        (adp / "signature").write_bytes(b"signature")
        (adp / "variant" / "aaaa.ipa").write_bytes(b"a" * 10)
        (adp / "variant" / "bbbb.ipa").write_bytes(b"b" * 30)
        (adp / "delta" / "cccc.ipa").write_bytes(b"c" * 5)
        return adp

    def test_version_points_at_the_adp_files(self):
        adp = self.make_adp()
        self.run_script("pal", "--adp", adp, "--asset-url", "https://example.com/pal-1.1-120/",
                        "--base-url", BASE, "--marketplace-id", "6700000000", "--out", self.dir / "pal.json")
        source = self.read("pal.json")
        self.assertTrue(source["identifier"].endswith(".pal"))
        app = source["apps"][0]
        self.assertEqual(app["marketplaceID"], "6700000000")
        [version] = app["versions"]
        self.assertEqual((version["version"], version["buildVersion"]), ("1.1", "120"))
        prefix = "https://example.com/pal-1.1-120"
        self.assertEqual(version["downloadURL"], f"{prefix}/manifest.json")
        self.assertEqual(version["assetURLs"], {
            "manifest": f"{prefix}/manifest.json",
            "signature": f"{prefix}/signature",
            "aaaa": f"{prefix}/aaaa.ipa",
            "bbbb": f"{prefix}/bbbb.ipa",
            "cccc": f"{prefix}/cccc.ipa",
        })
        self.assertEqual(version["size"], 30)
        self.assertNotIn("sha256", version)

    def test_refuses_another_apps_adp(self):
        adp = self.make_adp(apple_id="1")
        status = altstore.main(["pal", "--adp", str(adp), "--asset-url", "https://example.com/x",
                                "--base-url", BASE, "--marketplace-id", "6700000000",
                                "--out", str(self.dir / "pal.json")])
        self.assertEqual(status, 1)

    def test_refuses_an_adp_missing_a_variant(self):
        adp = self.make_adp()
        (adp / "variant" / "bbbb.ipa").unlink()
        status = altstore.main(["pal", "--adp", str(adp), "--asset-url", "https://example.com/x",
                                "--base-url", BASE, "--marketplace-id", "6700000000",
                                "--out", str(self.dir / "pal.json")])
        self.assertEqual(status, 1)


class TokenTests(unittest.TestCase):
    def test_der_signature_becomes_r_and_s(self):
        # r has a leading zero byte in DER (its high bit is set); s is short.
        r = bytes([0x80]) + bytes(31)
        s = bytes([0x01, 0x02])
        der = bytes([0x30, 4 + 33 + 2, 0x02, 33, 0x00]) + r + bytes([0x02, 2]) + s
        jose = altstore.der_to_jose(der)
        self.assertEqual(jose[:32], r)
        self.assertEqual(jose[32:], bytes(30) + s)


if __name__ == "__main__":
    unittest.main()
