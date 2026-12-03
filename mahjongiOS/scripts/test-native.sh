#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IOS_DIR="$ROOT/mahjongiOS/ios"
OUTPUT="$ROOT/mahjongiOS/dist"
mkdir -p "$OUTPUT"
rm -rf "$OUTPUT/native-tests.xcresult" "$OUTPUT/native-launch.png"
python3 "$ROOT/mahjongiOS/scripts/validate-native.py"
xcodegen generate --spec "$IOS_DIR/project.yml" --project "$IOS_DIR"
SIMULATOR="$(xcrun simctl list devices available --json | python3 -c '
import json, sys
runtimes = json.load(sys.stdin)["devices"]
for runtime, devices in runtimes.items():
    if ".iOS-" not in runtime:
        continue
    for device in devices:
        if device.get("isAvailable") and device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit(0)
sys.exit("No available iPhone simulator")
')"
xcodebuild \
  -project "$IOS_DIR/KouDianDian.xcodeproj" \
  -scheme KouDianDian \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIMULATOR" \
  -derivedDataPath "$OUTPUT/DerivedData" \
  -resultBundlePath "$OUTPUT/native-tests.xcresult" \
  -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO \
  test

# Capture the actual native launch screen after the hosted unit tests finish.
xcrun simctl launch "$SIMULATOR" com.fanxia5280.koudiandian
sleep 2
xcrun simctl io "$SIMULATOR" screenshot "$OUTPUT/native-launch.png"
