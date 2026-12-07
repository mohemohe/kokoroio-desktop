import base64
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
import zipfile

spec = importlib.util.spec_from_file_location("appcast", Path(__file__).with_name("update-appcast.py"))
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)


class AppcastTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.pages = self.root / "pages"
        key = appcast.openssl("genpkey", "-algorithm", "ED25519", "-outform", "DER")
        key_path = self.root / "private.der"
        key_path.write_bytes(key)
        public = appcast.openssl("pkey", "-inform", "DER", "-in", str(key_path), "-pubout", "-outform", "DER")
        self.public = base64.b64encode(public[-32:]).decode()
        self.secret = base64.b64encode(key).decode()
        self.environment = patch.dict(os.environ, {"SPARKLE_ED25519_PRIVATE_KEY": self.secret})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def release(self, version="1.2.3", build="42"):
        assets = self.root / version
        assets.mkdir(exist_ok=True)
        info = {"CFBundleIdentifier": "io.kokoro.desktop", "CFBundleShortVersionString": version,
                "CFBundleVersion": build, "SUPublicEDKey": self.public, "LSMinimumSystemVersion": "15.0",
                "SUFeedURL": "https://mohemohe.github.io/kokoroio-desktop/appcast.xml"}
        with zipfile.ZipFile(assets / f"KokoroDesktop-{version}-universal.zip", "w") as archive:
            archive.writestr("KokoroDesktop.app/Contents/Info.plist", plistlib.dumps(info))
        (assets / f"KokoroDesktop-{version}-universal.dmg").write_bytes(b"DMG fixture\n")
        with zipfile.ZipFile(assets / f"KokoroDesktop-{version}-windows-x64.zip", "w") as archive:
            archive.writestr("version.json", json.dumps({"version": version, "buildNumber": int(build), "platform": "windows-x64"}))
            archive.writestr("update-signing-public-key.txt", self.public)
        (assets / f"KokoroDesktop-{version}-windows-x64-setup.exe").write_bytes(b"MZ installer fixture\n")
        entries = [{"name": path.name, "size": path.stat().st_size,
                    "browser_download_url": f"https://github.com/mohemohe/kokoroio-desktop/releases/download/v{version}/{path.name}"}
                   for path in sorted(assets.iterdir())]
        (assets / "SHA256SUMS.txt").write_text("".join(f"{appcast.digest(assets / item['name'])}  {item['name']}\n" for item in entries))
        return {"tag_name": f"v{version}", "draft": False, "prerelease": False,
                "published_at": "2026-10-03T01:00:00Z", "assets": entries,
                "html_url": f"https://github.com/mohemohe/kokoroio-desktop/releases/tag/v{version}"}, assets

    def update(self, release, assets):
        appcast.update(release, assets, self.pages, self.public, "mohemohe/kokoroio-desktop")

    def test_versions_use_actual_macos_build_and_windows_semver_and_signatures_verify(self):
        release, assets = self.release()
        self.update(release, assets)
        for filename, version, suffix in [("appcast.xml", "42", "universal.dmg"),
                                          ("appcast-windows.xml", "1.2.3", "windows-x64-setup.exe")]:
            item = ET.parse(self.pages / filename).find("channel/item")
            self.assertEqual(item.findtext(appcast.NS("version")), version)
            enclosure = item.find("enclosure")
            signature = self.root / "signature.bin"
            signature.write_bytes(base64.b64decode(enclosure.get(appcast.NS("edSignature"))))
            public_der = self.root / "public.der"
            public_der.write_bytes(bytes.fromhex("302a300506032b6570032100") + base64.b64decode(self.public))
            appcast.openssl("pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(public_der),
                            "-rawin", "-in", str(assets / f"KokoroDesktop-1.2.3-{suffix}"), "-sigfile", str(signature))

    def test_rerun_is_idempotent_and_does_not_duplicate_release(self):
        release, assets = self.release()
        self.update(release, assets)
        previous = (self.pages / "appcast.xml").read_bytes()
        self.update(release, assets)
        self.assertEqual((self.pages / "appcast.xml").read_bytes(), previous)
        self.assertEqual(len(ET.parse(self.pages / "appcast.xml").findall("channel/item")), 1)

    def test_late_publication_cannot_reorder_an_older_build_as_latest(self):
        release, assets = self.release("1.3.0", "100")
        self.update(release, assets)
        release, assets = self.release("1.2.3", "42")
        self.update(release, assets)
        self.assertEqual(ET.parse(self.pages / "appcast.xml").findtext("channel/item/" + appcast.NS("version")), "100")
        self.assertEqual(ET.parse(self.pages / "appcast-windows.xml").findtext("channel/item/" + appcast.NS("version")), "1.3.0")

    def test_draft_and_prerelease_are_rejected_without_creating_feeds(self):
        release, assets = self.release()
        for field in ("draft", "prerelease"):
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.update({**release, field: True}, assets)
        self.assertFalse(self.pages.exists())

    def test_tampered_asset_does_not_replace_existing_feeds(self):
        release, assets = self.release()
        self.update(release, assets)
        previous = (self.pages / "appcast.xml").read_bytes()
        (assets / "KokoroDesktop-1.2.3-universal.dmg").write_bytes(b"Tampered!\n")
        with self.assertRaisesRegex(ValueError, "checksum mismatch"):
            self.update(release, assets)
        self.assertEqual((self.pages / "appcast.xml").read_bytes(), previous)

    def test_mismatched_private_key_is_rejected(self):
        release, assets = self.release()
        other = appcast.openssl("genpkey", "-algorithm", "ED25519", "-outform", "DER")
        with patch.dict(os.environ, {"SPARKLE_ED25519_PRIVATE_KEY": base64.b64encode(other).decode()}):
            with self.assertRaisesRegex(ValueError, "does not match"):
                self.update(release, assets)
        self.assertFalse(self.pages.exists())

    def test_assets_from_another_repository_are_rejected(self):
        release, assets = self.release()
        release["assets"][0]["browser_download_url"] = "https://example.com/update.dmg"
        with self.assertRaisesRegex(ValueError, "Invalid release asset URL"):
            self.update(release, assets)


if __name__ == "__main__":
    unittest.main()
