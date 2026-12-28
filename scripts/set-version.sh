#!/bin/bash
# Sets the version of both SDKs: scripts/set-version.sh 1.2.0
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: scripts/set-version.sh MAJOR.MINOR.PATCH" >&2
  exit 1
fi

perl -pi -e 's/^version = ".*"$/version = "'"$version"'"/' mixa-android/mixa-android/build.gradle.kts
perl -pi -e 's/(static let sdkVersion = )".*"/$1"'"$version"'"/' mixa-ios/Sources/MixaSDK/Internal/MixaClient.swift
perl -pi -e 's/(mixa-sdk", from: ")\d+\.\d+\.\d+/${1}'"$version"'/' README.md
for doc in README.md BRAND_GUIDE.md; do # the guide is not in the public repository
  [[ ! -f "$doc" ]] || perl -pi -e 's/(global\.mixa:mixa-android:)\d+\.\d+\.\d+/${1}'"$version"'/g' "$doc"
done

echo "Version is now $version. Add it to CHANGELOG.md, then run scripts/check-release.sh."
