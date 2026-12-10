"""Read-only checks usable on Windows. This is NOT Swift typechecking or an Xcode build."""
from pathlib import Path
import json
import plistlib
import re
import struct

ROOT = Path(__file__).resolve().parent
APP = ROOT / "GlassDrop"


def check(condition, label):
    if not condition:
        raise AssertionError(label)
    print("PASS", label)


def swift_structure(text, name):
    """Check delimiters with comments, nested strings, and Swift interpolation understood."""
    def quoted(i):
        i += 1
        while i < len(text):
            if text[i] == "\\":
                if text[i + 1:i + 2] == "(":
                    i = code(i + 2, interpolation=True)
                else:
                    i += 2
            elif text[i] == '"':
                return i + 1
            else:
                i += 1
        raise AssertionError(f"{name}: unterminated string")

    def code(i, interpolation=False):
        stack = ["("] if interpolation else []
        pairs = {")": "(", "]": "[", "}": "{"}
        while i < len(text):
            if text.startswith("//", i):
                end = text.find("\n", i)
                i = len(text) if end < 0 else end
            elif text.startswith("/*", i):
                depth = 1
                i += 2
                while depth and i < len(text):
                    if text.startswith("/*", i):
                        depth += 1
                        i += 2
                    elif text.startswith("*/", i):
                        depth -= 1
                        i += 2
                    else:
                        i += 1
                assert depth == 0, f"{name}: unterminated comment"
            elif text[i] == '"':
                i = quoted(i)
            elif text[i] in "([{":
                stack.append(text[i])
                i += 1
            elif text[i] in pairs:
                assert stack and stack.pop() == pairs[text[i]], f"{name}: mismatched delimiter at {i}"
                i += 1
                if interpolation and not stack:
                    return i
            else:
                i += 1
        assert not stack, f"{name}: unclosed delimiter"
        return i

    code(0)


def main():
    swift_files = sorted(APP.glob("*.swift"))
    check(len(swift_files) == 12, "12 Swift source files present")
    sources = {p.name: p.read_text(encoding="utf-8-sig") for p in swift_files}
    for name, source in sources.items():
        check(not re.search(r"^(<<<<<<<|=======|>>>>>>>)", source, re.M), f"{name}: no conflict markers")
        swift_structure(source, name)
        print("PASS", name + ": lexical delimiter/comment/string structure")

    store = sources["TransferStore.swift"]
    defined = set(re.findall(r"\bfunc\s+(\w+)\s*\(", store))
    called = set(re.findall(r"\bself\??\.(\w+)\s*\(", store))
    check(not called - defined, "all explicit self method calls in TransferStore resolve to declarations")
    check("private var activeUploadCount:" in store and "private func launchQueuedUploads()" in store,
          "interrupted upload queue declarations restored")
    check("try await FileIO.readChunk" in store and "try await FileIO.sha256" in store,
          "upload reads and hashes call isolated FileIO workers")
    check("await writer?.value" in store and "uploadClient.deleteUpload" in store,
          "cancel path contains writer drain and authenticated remote DELETE")

    lan = sources["LANClient.swift"]
    check("pin: nil" in lan and "completion(.cancelAuthenticationChallenge, nil)" in lan,
          "probe mode has no pin and cancels authentication")
    check("pin == fingerprint" in lan and "protectionSpace.host == endpoint.host" in lan and
          "protectionSpace.port == endpoint.port" in lan, "pin guard includes exact leaf SHA256, host and port")
    check(lan.count("completion(.useCredential") == 1, "one explicit credential acceptance site")
    check(lan.count("didReceive challenge: URLAuthenticationChallenge") == 4,
          "session and task authentication callbacks cover control and streaming sessions")
    check("HTTPRedirection" in lan and "completionHandler(nil)" in lan, "LAN sessions reject redirects")
    check('"Bearer \\(token)"' in lan and '"Authorization"' in lan,
          "authenticated requests include bearer header")
    check('"Range": "bytes=\\(existing)-"' in lan and '"Content-Range"' in lan and
          "UInt64(http.expectedContentLength) == remaining" in lan,
          "Range resume checks status, total remaining length and Content-Range")
    check("URLSessionDataDelegate" in lan and "handle?.write(contentsOf: data)" in lan,
          "downloads stream into a file rather than a full Data buffer")

    project = (ROOT / "project.yml").read_text(encoding="utf-8-sig")
    check('name: GlassDrop' in project and '  GlassDrop:' in project, "XcodeGen project and target remain GlassDrop")
    check('SWIFT_VERSION: "6.0"' in project and 'iOS: "26.0"' in project and
          'SWIFT_STRICT_CONCURRENCY: complete' in project, "Swift 6 / iOS 26 / complete concurrency settings present")
    check('INFOPLIST_FILE: GlassDrop/Info.plist' in project and 'GENERATE_INFOPLIST_FILE: NO' in project and
          'INFOPLIST_EXPAND_BUILD_SETTINGS: YES' in project, "raw Info plist expands build settings")
    plist = plistlib.loads((APP / "Info.plist").read_bytes())
    for key, value in {
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "GLASSDROP_GITHUB_OWNER": "$(GLASSDROP_GITHUB_OWNER)",
        "GLASSDROP_GITHUB_REPO": "$(GLASSDROP_GITHUB_REPO)",
    }.items():
        check(plist.get(key) == value, key + ": build variable preserved")
    check(plist.get("UIFileSharingEnabled") and plist.get("LSSupportsOpeningDocumentsInPlace"), "Files / Documents sharing enabled")
    check(plist.get("NSLocalNetworkUsageDescription") and
          plist["NSAppTransportSecurity"].get("NSAllowsLocalNetworking") and
          not plist["NSAppTransportSecurity"].get("NSAllowsArbitraryLoads"), "local network purpose and scoped ATS configuration")

    for metadata in APP.glob("Resources/Assets.xcassets/**/Contents.json"):
        content = json.loads(metadata.read_text(encoding="utf-8-sig"))
        check(content["info"]["version"] == 1, metadata.parent.name + ": asset JSON valid")
        for image in content.get("images", []):
            check((metadata.parent / image["filename"]).is_file(), image["filename"] + ": image exists")
    icon = APP / "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
    png = icon.read_bytes()
    check(png[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">II", png[16:24]) == (1024, 1024), "AppIcon PNG dimensions are 1024x1024")
    check(png[25] == 2, "AppIcon is RGB without an alpha channel")
    check(".glassEffect(.regular" in sources["ContentView.swift"] and "GlassEffectContainer(" in sources["ContentView.swift"],
          "official SwiftUI Liquid Glass calls present")
    check("runAutomaticChecks()" in sources["UpdateStore.swift"] and "12 * 60 * 60" in sources["UpdateStore.swift"],
          "foreground update monitor and twelve-hour throttle present")
    check("ReleaseMetadata.latestURL" in sources["UpdateStore.swift"] and
          "ReleaseMetadata.legacyAPIURL" in sources["UpdateStore.swift"],
          "updates prefer the stable Release asset and limit legacy API fallback")
    check("按公网出口 IP 共享额度" in sources["ReleaseMetadata.swift"] and
          'lowercased()' in sources["UpdateStore.swift"] and 'allHeaderFields' in sources["UpdateStore.swift"],
          "rate-limit message is based on GitHub response headers")
    check(all(f"FileRepresentation(importedContentType: .{kind})" in sources["FileIO.swift"]
              for kind in ("movie", "image", "item")),
          "PhotosPicker explicitly accepts movies, images and generic file representations")
    inbox = sources["AppGroupInbox.swift"]
    check("static func readPending()" in inbox and "static func acknowledge(" in inbox and
          "moveItem" not in inbox and "renameat(completedFD" in inbox,
          "share queue reads are non-destructive and receipts precede source cleanup")
    share_writer = (ROOT / "GlassDropShareExtension/ShareInboxWriter.swift").read_text(encoding="utf-8-sig")
    check("allowCoordinatedPathFallback: true" in share_writer and
          "error == EPERM || error == EACCES" in share_writer and
          "open(source.path, O_RDONLY | O_NOFOLLOW" in share_writer and
          "Self.validateRegularFile(descriptor)" in share_writer,
          "authorized provider path fallback is permission-only and keeps final-file validation")
    share_tests = (ROOT / "Tests/ShareInboxWriterTests.swift").read_text(encoding="utf-8-sig")
    check("shouldUseCoordinatedPathFallback(for: EPERM)" in share_tests and
          "shouldUseCoordinatedPathFallback(for: EACCES)" in share_tests and
          "shouldUseCoordinatedPathFallback(for: ELOOP)" in share_tests and
          "shouldUseCoordinatedPathFallback(for: ENOTDIR)" in share_tests,
          "share regressions cover permission and symlink traversal fallback boundaries")
    app_groups = re.findall(r'"(group\.[A-Za-z0-9.]+)"', inbox)
    extension_groups = re.findall(r'"(group\.[A-Za-z0-9.]+)"', share_writer)
    check(app_groups == extension_groups and app_groups[0] == "group.com.glassdrop.shared" and len(app_groups) == 6,
          "main app and share extension use the same ordered App Group fallbacks")
    check("await consumeShareInbox()" in store and "sharedQueueFiles" in store,
          "foreground connection recovery reads the stable shared queue")
    shared = sources["SharedUpload.swift"]
    secure = sources["SecureStore.swift"]
    check("SharedUpload.send" in store and "SharedUpload.cancel" in store and
          "SecureStore.saveForSharing" in store, "main app uses shared upload locking and publishes Keychain credentials")
    check("loadForSharing" in secure and "saveForSharing" in secure and
          "kSecAttrAccessGroup" in secure and "kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly" in secure,
          "shared credentials use an explicit Keychain group and device-only protection")
    check("flock" in shared and "LOCK_NB" in shared and "completeUpload" in shared and
          "AppGroupInbox.acknowledge" in shared, "shared uploader contains cross-process lock, server completion and receipt cleanup")
    for name in ("AppGroupInbox", "FileIO", "LANClient", "Models", "SecureStore", "SharedUpload"):
        check(f"- path: GlassDrop/{name}.swift" in project, name + ": compiled into Share Extension")
    extension = ROOT / "GlassDropShareExtension"
    for path in sorted(extension.glob("*.swift")):
        source = path.read_text(encoding="utf-8-sig")
        swift_structure(source, path.name)
        print("PASS", path.name + ": lexical structure")
    for path in (APP / "GlassDrop.entitlements", extension / "GlassDropShareExtension.entitlements"):
        values = plistlib.loads(path.read_bytes())
        check(values.get("com.apple.security.application-groups") == ["group.com.glassdrop.shared"],
              path.name + ": matching App Group")
    share_info = plistlib.loads((extension / "Info.plist").read_bytes())
    check(share_info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.share-services" and
          "public.item" in share_info["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"],
          "native Share Extension activation rule present")
    check(share_info.get("NSLocalNetworkUsageDescription") and
          share_info["NSAppTransportSecurity"].get("NSAllowsLocalNetworking") and
          not share_info["NSAppTransportSecurity"].get("NSAllowsArbitraryLoads"),
          "Share Extension declares local network purpose and scoped ATS")
    share_ui = (extension / "ShareViewController.swift").read_text(encoding="utf-8-sig")
    check("SharedUpload.send" in share_ui and "SecureStore.loadForSharing" in share_ui and
          "UIProgressView" in share_ui and "Windows 已收到" in share_ui,
          "share window sends directly and displays progress and Windows confirmation")
    check("- target: GlassDropShareExtension" in project and "embed: true" in project,
          "the main app embeds the system Share Extension")
    print("RESULT: static checks passed. Swift syntax/typechecking, XcodeGen generation, actool, code signing, simulator and device behavior remain unverified.")


if __name__ == "__main__":
    main()
