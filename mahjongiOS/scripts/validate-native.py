"""Validate native app inputs without Xcode or third-party Python packages."""
from pathlib import Path
import hashlib
import json
import plistlib
import re
import struct

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "mahjongiOS/ios/KouDianDian"
RESOURCES = APP / "Resources"
PROJECT = ROOT / "mahjongiOS/ios/project.yml"
SWIFT_SOURCES = list((APP / "Sources").glob("*.swift"))


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def png_info(path):
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", f"Invalid PNG: {path}")
    width, height, depth, color = struct.unpack(">IIBB", data[16:26])
    return width, height, depth, color


for code in range(34):
    original = ROOT / "assets/tiles" / f"{code}.png"
    bundled = RESOURCES / "Tiles" / f"{code}.png"
    require(bundled.is_file(), f"Missing native tile: {bundled}")
    require(original.read_bytes() == bundled.read_bytes(), f"Native tile differs: {code}")
    require(png_info(bundled)[:2] == (180, 240), f"Unexpected tile dimensions: {code}")

original_core = (ROOT / "utils/mahjong.js").read_bytes()
bundled_core = (RESOURCES / "Core/MahjongCore.js").read_bytes()
require(hashlib.sha256(original_core).digest() == hashlib.sha256(bundled_core).digest(),
        "Bundled rule engine is out of sync with utils/mahjong.js")

icon_set = RESOURCES / "Assets.xcassets/AppIcon.appiconset"
icon = png_info(icon_set / "AppIcon.png")
require(icon == (1024, 1024, 8, 2), "App icon must be an opaque 1024px RGB PNG")
icon_manifest = json.loads((icon_set / "Contents.json").read_text(encoding="utf-8"))
require(any(item.get("filename") == "AppIcon.png" for item in icon_manifest["images"]),
        "App icon is not referenced by its asset catalog")
with (RESOURCES / "PrivacyInfo.xcprivacy").open("rb") as file:
    privacy = plistlib.load(file)
require(privacy.get("NSPrivacyTracking") is False, "Unexpected privacy tracking setting")
require(SWIFT_SOURCES, "No native Swift sources")
require(list((ROOT / "mahjongiOS/ios/KouDianDianTests").glob("*.swift")), "No native tests")
project = PROJECT.read_text(encoding="utf-8")
require('iOS: "26.0"' in project and 'IPHONEOS_DEPLOYMENT_TARGET: "26.0"' in project,
        "Native Liquid Glass app must target iOS 26.0 or newer")
swift = "\n".join(path.read_text(encoding="utf-8") for path in SWIFT_SOURCES)
require(".glassEffect(" in swift and "GlassEffectContainer" in swift,
        "Native SwiftUI Liquid Glass effects must be present in app sources")
for legacy in (".ultraThinMaterial", ".thinMaterial", "#if compiler(", "if #available(iOS 26"):
    require(legacy not in swift, f"Legacy material/fallback code is not allowed: {legacy}")
version_match = re.search(r'^\s+MARKETING_VERSION:\s+"?(\d+\.\d+\.\d+)"?\s*$', project, re.MULTILINE)
require(version_match, "MARKETING_VERSION must use MAJOR.MINOR.PATCH")
print("PASS: tile copies, rule-engine checksum, app icon, privacy manifest, iOS 26+ deployment, native Liquid Glass, version and tests")
