#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IOS_DIR="$ROOT/mahjongiOS/ios"
OUTPUT_DIR="${1:-$ROOT/mahjongiOS/dist}"
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
DEFAULT_VERSION="$(awk '/MARKETING_VERSION:/ { print $2; exit }' "$IOS_DIR/project.yml")"
VERSION="${MARKETING_VERSION:-$DEFAULT_VERSION}"
BUILD="${CURRENT_PROJECT_VERSION:-1}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$BUILD" =~ ^[1-9][0-9]*$ ]]; then
  echo "Expected version MAJOR.MINOR.PATCH and a positive integer build number." >&2
  exit 1
fi
python3 "$ROOT/mahjongiOS/scripts/validate-native.py"
SCHEME="KouDianDian"
ARCHIVE="$OUTPUT_DIR/$SCHEME.xcarchive"
STAGING="$OUTPUT_DIR/unsigned-payload"
IPA="$OUTPUT_DIR/KouDianDian-v${VERSION}-build${BUILD}-unsigned.ipa"

case "$ARCHIVE" in "$OUTPUT_DIR/$SCHEME.xcarchive") ;; *) echo "Unsafe archive path" >&2; exit 1 ;; esac
case "$STAGING" in "$OUTPUT_DIR/unsigned-payload") ;; *) echo "Unsafe staging path" >&2; exit 1 ;; esac
rm -rf "$ARCHIVE" "$STAGING"
xcodegen generate --spec "$IOS_DIR/project.yml" --project "$IOS_DIR"
xcodebuild \
  -project "$IOS_DIR/$SCHEME.xcodeproj" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  archive

APP="$ARCHIVE/Products/Applications/$SCHEME.app"
if [[ ! -d "$APP" ]]; then
  echo "Archive did not contain $APP" >&2
  exit 1
fi
for code in {0..33}; do
  if [[ ! -f "$APP/$code.png" && ! -f "$APP/Tiles/$code.png" ]]; then
    echo "Archived app is missing tile $code.png" >&2
    exit 1
  fi
done
if [[ ! -f "$APP/MahjongCore.js" && ! -f "$APP/Core/MahjongCore.js" ]]; then
  echo "Archived app is missing the Mahjong rule engine." >&2
  exit 1
fi
if [[ -f "$APP/embedded.mobileprovision" ]]; then
  echo "Unexpected provisioning profile in unsigned app." >&2
  exit 1
fi
rm -rf "$STAGING"
mkdir -p "$STAGING/Payload"
/usr/bin/ditto "$APP" "$STAGING/Payload/$SCHEME.app"
rm -f "$IPA"
(cd "$STAGING" && /usr/bin/zip -qr "$IPA" Payload)
/usr/bin/unzip -t "$IPA" >/dev/null
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist" | grep -Fx 'com.fanxia5280.koudiandian'
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" | grep -Fx "$VERSION"
/usr/bin/codesign -dv "$APP" 2>&1 | tee "$OUTPUT_DIR/codesign-inspection.txt" || true
if grep -q 'Authority=' "$OUTPUT_DIR/codesign-inspection.txt"; then
  echo "Unexpected signing identity found in the CI archive." >&2
  exit 1
fi
(cd "$OUTPUT_DIR" && shasum -a 256 "$(basename "$IPA")") | tee "$IPA.sha256"
printf 'UNSIGNED_IPA=%s\n' "$IPA"
