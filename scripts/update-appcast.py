#!/usr/bin/env python3
"""Validate published release assets, sign updates, and upsert both appcasts.

SPARKLE_ED25519_PRIVATE_KEY is base64 PKCS#8 DER (as in awayuki-desktop).
Only the Python standard library and OpenSSL 3 are required.
"""
import argparse
import base64
from datetime import datetime
from email.utils import format_datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)
NS = lambda name: f"{{{SPARKLE}}}{name}"
VERSION = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\Z")


def openssl(*args):
    return subprocess.check_output([os.environ.get("OPENSSL", "openssl"), *args], stderr=subprocess.PIPE)


def signing_key(directory, public_key):
    private = base64.b64decode(os.environ["SPARKLE_ED25519_PRIVATE_KEY"].strip(), validate=True)
    # Enforce the Ed25519 PKCS#8 structure, never accept another key algorithm.
    if len(private) != 48 or private[:16] != bytes.fromhex("302e020100300506032b657004220420"):
        raise ValueError("Signing secret must be base64 PKCS#8 DER for Ed25519.")
    path = directory / "private.der"
    path.write_bytes(private)
    path.chmod(0o600)
    public_der = openssl("pkey", "-inform", "DER", "-in", str(path), "-pubout", "-outform", "DER")
    expected = base64.b64decode(public_key, validate=True)
    if len(expected) != 32 or public_der != bytes.fromhex("302a300506032b6570032100") + expected:
        raise ValueError("Signing secret does not match the public key embedded in the apps.")
    (directory / "public.der").write_bytes(public_der)
    return path


def sign(path, key):
    signature = openssl("pkeyutl", "-sign", "-keyform", "DER", "-inkey", str(key), "-rawin", "-in", str(path))
    if len(signature) != 64:
        raise ValueError("Unexpected Ed25519 signature length.")
    signature_file = key.parent / "signature.bin"
    signature_file.write_bytes(signature)
    openssl("pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(key.parent / "public.der"),
            "-rawin", "-in", str(path), "-sigfile", str(signature_file))
    return base64.b64encode(signature).decode("ascii")


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def archive_file(archive, name):
    matches = [entry for entry in archive.infolist() if entry.filename == name]
    if len(matches) != 1 or matches[0].file_size > 1024 * 1024:
        raise ValueError(f"Missing, duplicate, or oversized archive metadata: {name}")
    return archive.read(matches[0])


def feed(path, release, version, update_version, enclosure, signature, minimum_os, platform):
    if path.exists():
        if path.stat().st_size > 2 * 1024 * 1024:
            raise ValueError("Existing appcast is too large.")
        root = ET.parse(path).getroot()
        channel = root.find("channel")
        if root.tag != "rss" or channel is None:
            raise ValueError("Invalid existing appcast.")
    else:
        root = ET.Element("rss", version="2.0")
        channel = ET.SubElement(root, "channel")
        ET.SubElement(channel, "title").text = f"Kokoro Desktop Updates ({platform})"
        ET.SubElement(channel, "link").text = release["html_url"].split("/releases/")[0]
        ET.SubElement(channel, "description").text = "Published stable updates for Kokoro Desktop"
        ET.SubElement(channel, "language").text = "ja"
    for item in list(channel.findall("item")):
        if item.findtext(NS("shortVersionString")) == version:
            channel.remove(item)
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Kokoro Desktop {version}"
    ET.SubElement(item, "link").text = release["html_url"]
    ET.SubElement(item, NS("releaseNotesLink")).text = release["html_url"]
    ET.SubElement(item, NS("version")).text = update_version
    ET.SubElement(item, NS("shortVersionString")).text = version
    ET.SubElement(item, NS("minimumSystemVersion")).text = minimum_os
    published = datetime.fromisoformat(release["published_at"].replace("Z", "+00:00"))
    if published.utcoffset() is None:
        raise ValueError("Release publication time must include a timezone.")
    ET.SubElement(item, "pubDate").text = format_datetime(published)
    attrs = {"url": enclosure["browser_download_url"], "length": str(enclosure["size"]),
             "type": "application/octet-stream", NS("edSignature"): signature, NS("os"): platform}
    if platform == "windows-x64":
        attrs[NS("installerArguments")] = "/SILENT /SP- /NOICONS"
    ET.SubElement(item, "enclosure", attrs)
    items = channel.findall("item")
    # Sorting makes late publication and repeated runs safe. The macOS build
    # number comes from the release app, never this separate workflow's run number.
    items.sort(key=lambda entry: tuple(int(part) for part in entry.findtext(NS("version")).split(".")), reverse=True)
    for entry in channel.findall("item"):
        channel.remove(entry)
    channel.extend(items[:20])
    tree = ET.ElementTree(root)
    ET.indent(tree, space="    ")
    return ET.tostring(root, encoding="utf-8", xml_declaration=True) + b"\n"


def update(release, assets_dir, pages_dir, public_key, repository):
    if release.get("draft") or release.get("prerelease") or not release.get("published_at"):
        raise ValueError("Only published stable releases can update the appcasts.")
    tag = release["tag_name"]
    if not VERSION.fullmatch(tag):
        raise ValueError("Stable release tag must be vX.Y.Z.")
    version = tag[1:]
    base = f"https://github.com/{repository}/releases"
    if release["html_url"] != f"{base}/tag/{tag}":
        raise ValueError("Release URL does not match the repository and tag.")
    names = [f"KokoroDesktop-{version}-universal.{suffix}" for suffix in ("zip", "dmg")]
    names += [f"KokoroDesktop-{version}-windows-x64.zip", f"KokoroDesktop-{version}-windows-x64-setup.exe"]
    checksums = {}
    for line in (assets_dir / "SHA256SUMS.txt").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9._-]+)", line)
        if not match or match[2] in checksums:
            raise ValueError("Invalid or duplicate SHA256SUMS entry.")
        checksums[match[2]] = match[1]
    enclosures = {}
    for name in names:
        entries = [entry for entry in release["assets"] if entry["name"] == name]
        path = assets_dir / name
        if len(entries) != 1:
            raise ValueError(f"Expected exactly one release asset: {name}")
        entry = entries[0]
        if entry["browser_download_url"] != f"{base}/download/{tag}/{name}":
            raise ValueError(f"Invalid release asset URL: {name}")
        if entry["size"] <= 0 or path.stat().st_size != entry["size"] or digest(path) != checksums.get(name):
            raise ValueError(f"Release asset size/checksum mismatch: {name}")
        enclosures[name] = entry
    with zipfile.ZipFile(assets_dir / names[0]) as archive:
        info = plistlib.loads(archive_file(archive, "KokoroDesktop.app/Contents/Info.plist"))
    if info.get("CFBundleIdentifier") != "io.kokoro.desktop" or info.get("CFBundleShortVersionString") != version:
        raise ValueError("macOS app identity/version does not match the release.")
    build = info["CFBundleVersion"]
    if not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("macOS CFBundleVersion must be a positive build number.")
    if info.get("SUPublicEDKey") != public_key or info.get("SUFeedURL") != "https://mohemohe.github.io/kokoroio-desktop/appcast.xml":
        raise ValueError("macOS updater configuration does not match this feed/signing key.")
    minimum_os = info["LSMinimumSystemVersion"]
    if not re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", minimum_os):
        raise ValueError("Invalid macOS minimum system version.")
    with zipfile.ZipFile(assets_dir / names[2]) as archive:
        windows = json.loads(archive_file(archive, "version.json"))
        windows_key = archive_file(archive, "update-signing-public-key.txt").decode().strip()
    windows_build = windows.get("buildNumber")
    if (windows.get("version") != version or windows.get("platform") != "windows-x64" or windows_key != public_key
            or type(windows_build) is not int or windows_build <= 0):
        raise ValueError("Windows package identity/version/signing key does not match the release.")
    with tempfile.TemporaryDirectory(prefix="kokoro-appcast-") as temporary:
        key = signing_key(Path(temporary), public_key)
        mac = feed(pages_dir / "appcast.xml", release, version, build, enclosures[names[1]],
                   sign(assets_dir / names[1], key), minimum_os, "macos")
        win = feed(pages_dir / "appcast-windows.xml", release, version, version, enclosures[names[3]],
                   sign(assets_dir / names[3], key), "10.0.17763", "windows-x64")
    # Validate both feeds before touching either output file.
    pages_dir.mkdir(parents=True, exist_ok=True)
    (pages_dir / "appcast.xml").write_bytes(mac)
    (pages_dir / "appcast-windows.xml").write_bytes(win)
    (pages_dir / ".nojekyll").touch()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release-json", type=Path, required=True)
    parser.add_argument("--assets-dir", type=Path, required=True)
    parser.add_argument("--pages-dir", type=Path, required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--public-key", type=Path, default=Path("Resources/UpdateSigningPublicKey.txt"))
    args = parser.parse_args()
    update(json.loads(args.release_json.read_text()), args.assets_dir, args.pages_dir,
           args.public_key.read_text().strip(), args.repository)
    print("Validated, signed, and updated both appcasts.")


if __name__ == "__main__":
    main()
