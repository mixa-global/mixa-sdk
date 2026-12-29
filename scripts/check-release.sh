#!/bin/bash
# Run before every release. Checks that the version is the same everywhere and runs all tests.
# Set IOS_DEVICE to use another simulator.
set -euo pipefail
cd "$(dirname "$0")/.."

android=$(sed -n 's/^version = "\(.*\)"$/\1/p' mixa-android/mixa-android/build.gradle.kts)
ios=$(sed -n 's/.*static let sdkVersion = "\(.*\)".*/\1/p' mixa-ios/Sources/MixaSDK/Internal/MixaClient.swift)

base="${android%%-*}" # what the SDKs report to the server

fail() { echo "Not ready: $1" >&2; exit 1; }

[[ -n "$android" ]] || fail "no Android version found"
[[ "$base" == "$ios" ]] || fail "Android is $android but iOS is $ios. Run scripts/set-version.sh"
grep -q "^## $base\b" CHANGELOG.md || fail "CHANGELOG.md has no entry for $base"
for doc in README.md BRAND_GUIDE.md BRAND_GUIDE_ANDROID.md; do
  [[ ! -f "$doc" ]] || grep -q "global.mixa:mixa-android:$android\"" "$doc" || fail "$doc shows another version"
done
grep -q "mixa-sdk\", from: \"$base\"" README.md || fail "README.md shows another iOS version"

(cd mixa-android && ./gradlew -q test lint assembleRelease)
xcodebuild test -quiet -scheme MixaSDK \
  -destination "platform=iOS Simulator,name=${IOS_DEVICE:-iPhone 18 Pro}"

echo "Ready to release $android"
