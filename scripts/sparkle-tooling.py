#!/usr/bin/env python3
"""Build-time Sparkle metadata/configuration. Run with python3 -I; no private keys.

framework ROOT [ARCH ...] resolves only the checksum-validated SwiftPM artifact.
configure ROOT APP creates host entitlements and Info.plist from build env inputs.
appcast APP ARCHIVE SIGNATURE_JSON DOWNLOAD_URL OUTPUT creates one checked item.
SIGNATURE_JSON is public output from update-sign.swift sign; never pass a private key.
"""
import base64
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import urllib.parse
import xml.etree.ElementTree as ET
import zipfile

VERSION = "2.10.1"
REVISION = "ab7d71291238df6e0492143b120c9b696a35f603"
CHECKSUM = "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
SOURCE = "https://github.com/sparkle-project/Sparkle"
ARTIFACT_URL = f"{SOURCE}/releases/download/{VERSION}/Sparkle-for-Swift-Package-Manager.zip"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def load_plist(path):
    with Path(path).open("rb") as stream:
        return plistlib.load(stream)


def write_plist(path, value):
    with Path(path).open("wb") as stream:
        plistlib.dump(value, stream, sort_keys=False)


def decode64(value, length, label):
    try:
        decoded = base64.b64decode(value, validate=True)
    except (ValueError, TypeError):
        raise ValueError(f"Invalid {label}: expected base64") from None
    require(len(decoded) == length, f"Invalid {label}: expected {length} bytes")
    return decoded


def validate_url(value, mode):
    require(isinstance(value, str) and value and not re.search(r"[\s\x00-\x1f\x7f]", value), "Invalid update URL")
    parsed = urllib.parse.urlsplit(value)
    require(parsed.hostname and "@" not in parsed.netloc and not parsed.fragment,
            "Update URL requires a host and cannot contain credentials or a fragment")
    _ = parsed.port  # Reject malformed/out-of-range ports.
    require(parsed.path and parsed.path != "/", "Update URL requires an artifact/feed path")
    if mode == "local-qa":
        require(parsed.scheme == "http" and parsed.hostname == "localhost", "Local QA URL must use http://localhost with an explicit artifact/feed path")
    else:
        require(mode == "production" and parsed.scheme == "https", "Production update URLs must use HTTPS")
        require(parsed.hostname not in {"localhost", "127.0.0.1", "::1"} and not parsed.hostname.endswith(".localhost"),
                "Loopback feeds require local-qa mode")
    return parsed


def framework(root, arches):
    root = Path(root).resolve()
    pins = json.loads((root / "Package.resolved").read_text())["pins"]
    matches = [pin for pin in pins if pin["identity"] == "sparkle"]
    require(len(matches) == 1, "Sparkle must be pinned in Package.resolved")
    pin = matches[0]
    require(pin["location"].removesuffix(".git") == SOURCE and pin["state"].get("version") == VERSION
            and pin["state"].get("revision") == REVISION, "Unexpected Sparkle package source/version/revision")
    state = json.loads((root / ".build/workspace-state.json").read_text())["object"]
    artifacts = [item for item in state["artifacts"] if item["packageRef"]["identity"] == "sparkle"
                 and item["targetName"] == "Sparkle"]
    require(len(artifacts) == 1, "Resolve Sparkle before packaging; expected one SwiftPM artifact")
    artifact = artifacts[0]
    require(artifact["kind"] == "xcframework" and artifact["packageRef"]["location"].removesuffix(".git") == SOURCE,
            "Unexpected Sparkle artifact source/kind")
    require(artifact["source"].get("checksum") == CHECKSUM and artifact["source"].get("url") == ARTIFACT_URL
            and artifact["source"].get("type") == "remote", "Unexpected Sparkle artifact checksum/URL")
    xcframework = Path(artifact["path"]).resolve(strict=True)
    require(xcframework.is_relative_to((root / ".build/artifacts").resolve()), "Artifact escapes SwiftPM artifact directory")
    libraries = [entry for entry in load_plist(xcframework / "Info.plist")["AvailableLibraries"]
                 if entry["SupportedPlatform"] == "macos" and not entry.get("SupportedPlatformVariant")
                 and set(arches).issubset(entry["SupportedArchitectures"])]
    require(len(libraries) == 1, "Expected one compatible Sparkle macOS framework slice")
    library = libraries[0]
    result = (xcframework / library["LibraryIdentifier"] / library["LibraryPath"]).resolve(strict=True)
    require(result.is_relative_to(xcframework), "Framework path escapes XCFramework")
    info = load_plist(result / "Resources/Info.plist")
    require(info["CFBundleIdentifier"] == "org.sparkle-project.Sparkle" and info["CFBundleShortVersionString"] == VERSION,
            "Unexpected embedded framework version/identity")
    for path in result.rglob("*"):
        if path.is_symlink():
            require(path.resolve(strict=True).is_relative_to(result), "Framework symlink escapes its bundle")
    print(result)


def configure(root, app):
    root, app = Path(root), Path(app)
    info = load_plist(app / "Contents/Info.plist")
    bundle_id = os.environ.get("SHELF_BUNDLE_ID", info["CFBundleIdentifier"])
    require(re.fullmatch(r"[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+", bundle_id), "Invalid SHELF_BUNDLE_ID")
    info["CFBundleIdentifier"] = bundle_id
    for env, key in [("SHELF_APP_VERSION", "CFBundleShortVersionString"), ("SHELF_APP_BUILD", "CFBundleVersion")]:
        if env in os.environ:
            require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", os.environ[env]), f"Invalid {env}: expected numeric version components")
            info[key] = os.environ[env]
    feed, public_key = os.environ.get("SHELF_UPDATE_FEED_URL", ""), os.environ.get("SHELF_UPDATE_PUBLIC_ED_KEY", "")
    require(bool(feed) == bool(public_key), "Supply both SHELF_UPDATE_FEED_URL and SHELF_UPDATE_PUBLIC_ED_KEY")
    mode = os.environ.get("SHELF_UPDATE_MODE", "production" if feed else "disabled")
    require(mode in {"disabled", "production", "local-qa"}, "Invalid SHELF_UPDATE_MODE")
    require(bool(feed) == (mode != "disabled"), "Enabled updater requires feed/key; disabled mode cannot carry feed/key")
    # Source must stay free of deployment-specific configuration and ATS exceptions.
    require("NSAppTransportSecurity" not in info, "Configure ATS only in generated QA bundle")
    for key in ("SUFeedURL", "SUPublicEDKey"):
        info.pop(key, None)
    if mode != "disabled":
        validate_url(feed, mode)
        decode64(public_key, 32, "Sparkle public key")
        info.update(SUFeedURL=feed, SUPublicEDKey=public_key)
    if mode == "local-qa":
        require(bundle_id.startswith("app.shelf.qa."), "Local updater QA requires an isolated app.shelf.qa.* bundle ID")
        info["NSAppTransportSecurity"] = {"NSExceptionDomains": {"localhost": {"NSExceptionAllowsInsecureHTTPLoads": True}}}
    info.update(ShelfUpdateMode=mode, SUEnableInstallerLauncherService=True, SUEnableDownloaderService=False,
                SUEnableAutomaticChecks=False, SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=False,
                SUEnableSystemProfiling=False, SUSendProfileInfo=False)
    entitlements = load_plist(root / "Resources/Shelf.entitlements")
    require(entitlements.get("com.apple.security.app-sandbox") is True
            and entitlements.get("com.apple.security.network.client") is True, "Host requires sandbox and outbound network entitlement")
    entitlements["com.apple.security.temporary-exception.mach-lookup.global-name"] = [f"{bundle_id}-spks", f"{bundle_id}-spki"]
    write_plist(app / "Contents/Info.plist", info)
    write_plist(app / "Contents/Resources/Shelf.entitlements", entitlements)
    print(f"Updater configuration: {mode}")


def appcast(app, archive, signature_file, download_url, output):
    app, archive, output = Path(app).resolve(strict=True), Path(archive).resolve(strict=True), Path(output)
    info = load_plist(app / "Contents/Info.plist")
    mode = info.get("ShelfUpdateMode", "disabled")
    require(mode != "disabled", "Cannot create appcast for an unconfigured updater")
    validate_url(info.get("SUFeedURL"), mode)
    validate_url(download_url, mode)
    if mode == "local-qa":
        require(info["CFBundleIdentifier"].startswith("app.shelf.qa."), "Local feed requires QA identity")
    require(urllib.parse.unquote(urllib.parse.urlsplit(download_url).path.rsplit("/", 1)[-1]) == archive.name,
            "Download URL filename must match the final archive")
    require(archive.suffix == ".zip" and archive.is_file(), "Expected final ZIP archive")
    with zipfile.ZipFile(archive) as zipped:
        metadata = [entry for entry in zipped.infolist()
                    if re.fullmatch(r"[^/]+\.app/Contents/Info\.plist", entry.filename)]
        require(len(metadata) == 1 and metadata[0].file_size <= 1024 * 1024, "Expected one bounded application Info.plist in archive")
        require(plistlib.loads(zipped.read(metadata[0])) == info, "Archive Info.plist differs from supplied app")
    public_key = info.get("SUPublicEDKey", "")
    decode64(public_key, 32, "Sparkle public key")
    signed = json.loads(Path(signature_file).read_text())
    require(signed.get("publicKey") == public_key, "Archive signing public key differs from bundled public key")
    require(signed.get("length") == archive.stat().st_size, "Archive size differs from signed metadata")
    signature = signed["edSignature"]
    decode64(signature, 64, "EdDSA signature")
    # Verify with our own CryptoKit program; never invoke a downloaded SDK executable.
    subprocess.run(["swift", str(Path(__file__).with_name("update-sign.swift")), "verify", public_key, signature, str(archive)], check=True)
    ET.register_namespace("sparkle", SPARKLE_NS)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Shelf Updates"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"Shelf {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})"
    ET.SubElement(item, "pubDate").text = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    ET.SubElement(item, f"{{{SPARKLE_NS}}}minimumSystemVersion").text = info["LSMinimumSystemVersion"]
    ET.SubElement(item, "enclosure", {
        "url": download_url, "length": str(archive.stat().st_size), "type": "application/octet-stream",
        f"{{{SPARKLE_NS}}}version": info["CFBundleVersion"],
        f"{{{SPARKLE_NS}}}shortVersionString": info["CFBundleShortVersionString"],
        f"{{{SPARKLE_NS}}}edSignature": signature,
    })
    ET.indent(rss)
    with output.open("xb") as stream:
        ET.ElementTree(rss).write(stream, encoding="utf-8", xml_declaration=True)
    print(f"Created verified local feed: {output}")


def main():
    args = sys.argv[1:]
    if len(args) >= 2 and args[0] == "framework":
        framework(args[1], args[2:])
    elif len(args) == 3 and args[0] == "configure":
        configure(*args[1:])
    elif len(args) == 6 and args[0] == "appcast":
        appcast(*args[1:])
    else:
        raise ValueError(__doc__.strip())


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        print(f"Sparkle tooling: {error}", file=sys.stderr)
        sys.exit(2)
