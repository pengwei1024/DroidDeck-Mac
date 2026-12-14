#!/bin/bash
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
mkdir -p .build/cache
developer="$(xcode-select -p)"
sdk="$(xcrun --show-sdk-path)"
if [[ "$(xcrun swiftc -version)" == *"Swift version 5.10"* && -d "$developer/SDKs/MacOSX14.5.sdk" ]]; then
  sdk="$developer/SDKs/MacOSX14.5.sdk"
fi
# Some Command Line Tools installs contain two maps declaring SwiftBridging.
# Hide the duplicate only in this compilation, without editing the SDK.
maps="$developer/usr/include/swift"
if [[ -f "$maps/bridging.modulemap" && -f "$maps/module.modulemap" ]] && grep -q 'module SwiftBridging' "$maps/module.modulemap"; then
  touch .build/empty.map
  overlay="$root/.build/overlay.yaml"
  printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/.build/empty.map"}]}\n' "$maps" "$root" > "$overlay"
  set -- -vfsoverlay "$overlay" -Xcc -ivfsoverlay -Xcc "$overlay" "$@"
fi
exec xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -sdk "$sdk" -module-cache-path "$root/.build/cache" "$@"
