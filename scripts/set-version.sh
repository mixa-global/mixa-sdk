#!/bin/bash
# Sets the version of both SDKs: scripts/set-version.sh 1.2.0 (or 1.2.0-beta.1)
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-}"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ ]]; then
  echo "Usage: scripts/set-version.sh MAJOR.MINOR.PATCH[-beta.N]" >&2
  exit 1
fi
base="${version%%-*}" # what the SDKs report to the server

perl -pi -e 's/^version = ".*"$/version = "'"$version"'"/' mixa-android/mixa-android/build.gradle.kts
perl -pi -e 's/(static let sdkVersion = )".*"/$1"'"$base"'"/' mixa-ios/Sources/MixaSDK/Internal/MixaClient.swift
perl -pi -e 's/(mixa-sdk", from: ")\d+\.\d+\.\d+/${1}'"$base"'/' README.md
for doc in README.md BRAND_GUIDE*.md; do # the guides are not in the public repository
  [[ ! -f "$doc" ]] || perl -pi -e 's/(global\.mixa:mixa-android:)\d+\.\d+\.\d+(-\w+\.\d+)?/${1}'"$version"'/g' "$doc"
done

echo "Version is now $version. Add it to CHANGELOG.md, then run scripts/check-release.sh."
