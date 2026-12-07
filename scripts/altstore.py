#!/usr/bin/env python3
"""Publishes Dolphin to AltStore: writes the AltStore sources, and fetches the packages Apple makes
for AltStore PAL. See docs/altstore.md. The standard library and `openssl` only.

Two sources, from the same metadata (altstore/source.json):

- AltStore Classic (`altstore.json`): the IPA that CI builds and signs ad hoc
  (scripts/package-ipa.sh). AltStore signs it again on the device with the user's own Apple ID.
- AltStore PAL (`altstore-pal.json`): the alternative distribution package (ADP) that Apple makes
  once it has notarized a version: `manifest.json`, `signature` and an encrypted `.ipa` per device
  variant (and per earlier version, for updates). AltStore takes the files from wherever the source
  says: `downloadURL` is the manifest's URL, and `assetURLs` maps each file's name, without its
  extension, to its URL. The files must be published exactly as Apple made them.

Usage:
  altstore.py classic --ipa <file> --download-url <url> --base-url <url> [--previous <source>]
                      [--description <text>] --out <file>
      adds the IPA's version to the Classic source.
  altstore.py pal --adp <dir> --asset-url <url prefix> --base-url <url> --marketplace-id <id>
                  [--previous <source>] [--description <text>] --out <file>
      adds a notarized version to the PAL source. <dir> holds the ADP's files; each is published
      as <url prefix>/<file name>.
  altstore.py adp-id --app <Apple ID> --version <version>
      prints the ID of the ADP that Apple made for an iOS version, with the App Store Connect API.
      Reads ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (the .p8 file) from the environment.
  altstore.py fetch-adp --adp-id <id> --out <dir> [--timeout <seconds>]
      asks AltStore to fetch the ADP from Apple, waits until it has, downloads it and unpacks it
      into <dir>.

<base-url> is where the source itself and the icon (icon.png) are published.
"""

from __future__ import annotations

import argparse
import base64
import datetime
import hashlib
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "altstore" / "source.json"
# The entitlements of the app and the share extension. AltStore lists them before installing, and
# refuses an app that asks for one the source doesn't list.
ENTITLEMENTS = [ROOT / "dolphin" / "dolphin-iOS.entitlements",
                ROOT / "ShareExtension" / "ShareExtension-iOS.entitlements"]
# Versions kept in a source, newest first. AltStore offers the first one it can install.
KEPT_VERSIONS = 10
ALTSTORE_API = "https://api.altstore.io"
ASC_API = "https://api.appstoreconnect.apple.com"
ADP_ID = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
USER_AGENT = "dolphin-altstore-publisher"


class Error(Exception):
    pass


def say(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


# Sources -----------------------------------------------------------------------------------------

def load_source(previous: pathlib.Path | None, base_url: str, pal: bool) -> dict:
    """The template, with the versions of the previously published source, if there's one."""
    source = json.loads(TEMPLATE.read_text())
    base_url = base_url.rstrip("/")
    source["iconURL"] = f"{base_url}/icon.png"
    app = source["apps"][0]
    app["iconURL"] = f"{base_url}/icon.png"
    app["versions"] = []
    if pal:
        source["identifier"] += ".pal"
        source["name"] += " (AltStore PAL)"
    if previous and previous.exists():
        old = json.loads(previous.read_text())
        old_apps = [a for a in old.get("apps") or [] if a.get("bundleIdentifier") == app["bundleIdentifier"]]
        if old_apps:
            app["versions"] = old_apps[0].get("versions") or []
            if pal and old_apps[0].get("marketplaceID"):
                app["marketplaceID"] = old_apps[0]["marketplaceID"]
    return source


def entitlement_keys(files=ENTITLEMENTS) -> list[str]:
    keys: set[str] = set()
    for file in files:
        keys.update(plistlib.loads(file.read_bytes()).keys())
    return sorted(keys)


def usage_descriptions(info_plists: list[dict]) -> dict:
    """The privacy usage descriptions (NS…UsageDescription) of the bundles' Info.plists."""
    privacy = {}
    for info in info_plists:
        for key, value in info.items():
            if key.startswith("NS") and key.endswith("UsageDescription") and isinstance(value, str):
                privacy[key] = value
    return privacy


def add_version(source: dict, entry: dict, privacy: dict) -> dict:
    """Adds a version to the source's app, first, replacing an entry for the same build."""
    app = source["apps"][0]
    versions = [v for v in app.get("versions") or []
                if (v.get("version"), v.get("buildVersion")) != (entry["version"], entry["buildVersion"])]
    app["versions"] = ([entry] + versions)[:KEPT_VERSIONS]
    app["appPermissions"] = {"entitlements": entitlement_keys(), "privacy": privacy}
    return source


def now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def ipa_info_plists(ipa: pathlib.Path) -> list[dict]:
    """The Info.plists of the app and its extensions in an IPA, the app's first."""
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        app = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(app) != 1:
            raise Error(f"{ipa} has no app in Payload/.")
        extensions = sorted(n for n in names if re.fullmatch(r"Payload/[^/]+\.app/PlugIns/[^/]+\.appex/Info\.plist", n))
        return [plistlib.loads(archive.read(n)) for n in app + extensions]


def classic(args) -> None:
    ipa = pathlib.Path(args.ipa)
    infos = ipa_info_plists(ipa)
    info = infos[0]
    source = load_source(args.previous and pathlib.Path(args.previous), args.base_url, pal=False)
    bundle_id = source["apps"][0]["bundleIdentifier"]
    if info.get("CFBundleIdentifier") != bundle_id:
        raise Error(f"The IPA is {info.get('CFBundleIdentifier')}, not {bundle_id}.")
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    entry = {
        "version": version,
        "buildVersion": build,
        "date": now(),
        "localizedDescription": args.description or f"Dolphin {version} ({build}).",
        "downloadURL": args.download_url,
        "size": ipa.stat().st_size,
        "sha256": sha256(ipa),
        "minOSVersion": info["MinimumOSVersion"],
    }
    add_version(source, entry, usage_descriptions(infos))
    write(source, args.out)
    say(f"Added Dolphin {version} ({build}) to the AltStore Classic source.")


def adp_files(adp: pathlib.Path) -> dict[str, pathlib.Path]:
    """The ADP's files by name: they're published side by side, so each name must be unique."""
    files: dict[str, pathlib.Path] = {}
    for path in sorted(p for p in adp.rglob("*") if p.is_file()):
        if path.name in files:
            raise Error(f"The ADP has two files named {path.name}.")
        files[path.name] = path
    for required in ("manifest.json", "signature"):
        if required not in files:
            raise Error(f"The ADP has no {required}.")
    return files


def pal(args) -> None:
    adp = pathlib.Path(args.adp)
    files = adp_files(adp)
    manifest = json.loads(files["manifest.json"].read_bytes())
    source = load_source(args.previous and pathlib.Path(args.previous), args.base_url, pal=True)
    app = source["apps"][0]
    if manifest.get("bundleId") != app["bundleIdentifier"]:
        raise Error(f"The ADP is {manifest.get('bundleId')}, not {app['bundleIdentifier']}.")
    if str(manifest.get("appleItemId")) != args.marketplace_id:
        raise Error(f"The ADP is the app {manifest.get('appleItemId')}, not {args.marketplace_id}.")
    app["marketplaceID"] = args.marketplace_id

    variants = [pathlib.PurePosixPath(v["assetPath"]).name for v in manifest.get("variants") or []]
    deltas = [pathlib.PurePosixPath(d["assetPath"]).name for d in manifest.get("deltas") or []]
    if not variants:
        raise Error("The ADP's manifest lists no variant.")
    missing = [name for name in variants + deltas if name not in files]
    if missing:
        raise Error(f"The ADP lacks files its manifest lists: {', '.join(missing)}.")

    prefix = args.asset_url.rstrip("/")
    asset_urls = {}
    for name in files:
        key = "manifest" if name == "manifest.json" else name.removesuffix(".ipa")
        asset_urls[key] = f"{prefix}/{urllib.parse.quote(name)}"
    version, build = manifest["shortVersionString"], manifest["bundleVersion"]
    entry = {
        "version": version,
        "buildVersion": build,
        "date": now(),
        "localizedDescription": args.description or f"Dolphin {version} ({build}).",
        "downloadURL": asset_urls["manifest"],
        "assetURLs": asset_urls,
        "size": max(files[name].stat().st_size for name in variants),
        "minOSVersion": (manifest.get("minimumSystemVersions") or {}).get("ios", "26.0"),
    }
    # The variants are encrypted, so the usage descriptions come from the previous version's.
    privacy = (app.get("appPermissions") or {}).get("privacy") or {}
    add_version(source, entry, privacy)
    write(source, args.out)
    say(f"Added Dolphin {version} ({build}) to the AltStore PAL source.")


def write(source: dict, out: str) -> None:
    pathlib.Path(out).write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")


# App Store Connect ---------------------------------------------------------------------------------

def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_jose(der: bytes) -> bytes:
    """An ECDSA P-256 signature, from the DER that `openssl dgst` writes to the `r || s` of a JWT."""
    def read_int(data: bytes, offset: int) -> tuple[int, int]:
        if data[offset] != 0x02:
            raise Error("openssl's signature isn't DER.")
        length = data[offset + 1]
        start = offset + 2
        return int.from_bytes(data[start:start + length], "big"), start + length

    if der[0] != 0x30:
        raise Error("openssl's signature isn't DER.")
    offset = 3 if der[1] & 0x80 else 2
    r, offset = read_int(der, offset)
    s, _ = read_int(der, offset)
    return r.to_bytes(32, "big") + s.to_bytes(32, "big")


def asc_token() -> str:
    try:
        key_id, issuer, key_path = (os.environ[name] for name in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"))
    except KeyError as missing:
        raise Error(f"{missing} isn't set.") from None
    issued = int(time.time())
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    payload = {"iss": issuer, "iat": issued, "exp": issued + 600, "aud": "appstoreconnect-v1"}
    signing_input = f"{b64url(json.dumps(header).encode())}.{b64url(json.dumps(payload).encode())}"
    result = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path], input=signing_input.encode(),
                            capture_output=True)
    if result.returncode != 0:
        raise Error("openssl couldn't sign the App Store Connect token with ASC_KEY_PATH.")
    return f"{signing_input}.{b64url(der_to_jose(result.stdout))}"


def request_json(method: str, url: str, body=None, token: str | None = None, missing_ok=False):
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, method=method,
                                     headers={"Accept": "application/json", "User-Agent": USER_AGENT})
    if data is not None:
        request.add_header("Content-Type", "application/json")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            text = response.read().decode()
    except urllib.error.HTTPError as error:
        if missing_ok and error.code == 404:
            return None
        detail = error.read().decode(errors="replace")[:500]
        raise Error(f"{method} {urllib.parse.urlsplit(url).path} answered HTTP {error.code}: {detail}") from None
    except urllib.error.URLError as error:
        raise Error(f"{method} {url} failed: {error.reason}") from None
    return json.loads(text) if text.strip() else {}


def adp_id(args) -> None:
    token = asc_token()
    query = urllib.parse.urlencode({"filter[versionString]": args.version, "filter[platform]": "IOS"})
    versions = request_json("GET", f"{ASC_API}/v1/apps/{args.app}/appStoreVersions?{query}", token=token)
    matching = [v for v in versions.get("data") or [] if v.get("attributes", {}).get("versionString") == args.version]
    if not matching:
        raise Error(f"App Store Connect has no iOS version {args.version} for the app {args.app}.")
    package = request_json("GET", f"{ASC_API}/v1/appStoreVersions/{matching[0]['id']}/alternativeDistributionPackage",
                           token=token, missing_ok=True)
    package_id = ((package or {}).get("data") or {}).get("id")
    if not package_id:
        raise Error(f"Version {args.version} has no alternative distribution package yet: Apple makes one when "
                    f"it accepts the version for notarization.")
    if not ADP_ID.match(package_id):
        raise Error("App Store Connect gave an ADP ID that isn't a UUID.")
    print(package_id)


# AltStore ------------------------------------------------------------------------------------------

def fetch_adp(args) -> None:
    if not ADP_ID.match(args.adp_id):
        raise Error("The ADP ID must be a UUID.")
    # Harmless if AltStore has already fetched it.
    request_json("POST", f"{ALTSTORE_API}/adps", {"adpID": args.adp_id})
    deadline = time.monotonic() + args.timeout
    while True:
        status = request_json("GET", f"{ALTSTORE_API}/adps/{args.adp_id}") or {}
        url = status.get("downloadURL")
        if url:
            break
        if time.monotonic() > deadline:
            raise Error(f"AltStore hasn't fetched ADP {args.adp_id} yet (status: {status.get('status')!r}). "
                        f"Try again later.")
        say(f"ADP {args.adp_id}: {status.get('status', 'waiting')}")
        time.sleep(30)
    if urllib.parse.urlsplit(url).scheme != "https":
        raise Error(f"AltStore's download URL isn't https: {url}")
    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        archive = pathlib.Path(work) / "adp.zip"
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(request, timeout=600) as response, open(archive, "wb") as handle:
            while block := response.read(1 << 20):
                handle.write(block)
        with zipfile.ZipFile(archive) as package:
            for member in package.infolist():
                target = (out / member.filename).resolve()
                if not target.is_relative_to(out.resolve()):
                    raise Error(f"The ADP has a file outside its folder: {member.filename}")
            package.extractall(out)
    say(f"Unpacked ADP {args.adp_id} into {out}.")


# Command line --------------------------------------------------------------------------------------

def parse(argv: list[str]):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    command = commands.add_parser("classic")
    command.add_argument("--ipa", required=True)
    command.add_argument("--download-url", required=True)
    command.add_argument("--base-url", required=True)
    command.add_argument("--previous")
    command.add_argument("--description")
    command.add_argument("--out", required=True)
    command.set_defaults(run=classic)

    command = commands.add_parser("pal")
    command.add_argument("--adp", required=True)
    command.add_argument("--asset-url", required=True)
    command.add_argument("--base-url", required=True)
    command.add_argument("--marketplace-id", required=True)
    command.add_argument("--previous")
    command.add_argument("--description")
    command.add_argument("--out", required=True)
    command.set_defaults(run=pal)

    command = commands.add_parser("adp-id")
    command.add_argument("--app", required=True)
    command.add_argument("--version", required=True)
    command.set_defaults(run=adp_id)

    command = commands.add_parser("fetch-adp")
    command.add_argument("--adp-id", required=True)
    command.add_argument("--out", required=True)
    command.add_argument("--timeout", type=float, default=900)
    command.set_defaults(run=fetch_adp)

    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse(argv)
    try:
        args.run(args)
    except Error as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
