#!/bin/bash
# Rebuild the optional Android-side helper. A normal Mac build uses the checked-in dex.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
platform="$sdk/platforms/android-35/android.jar"
d8="$sdk/build-tools/35.0.0/d8"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}"
mkdir -p .build
out="$(mktemp -d "$PWD/.build/app-labels.XXXXXXXX")"
trap 'rm -rf "$out"' EXIT
"$JAVA_HOME/bin/javac" -encoding UTF-8 --release 8 -g:none -cp "$platform" -d "$out" Sources/Android/AppLabels.java
"$d8" --release --min-api 24 --lib "$platform" --output "$out" "$out/com/apkfuns/droiddeck/AppLabels.class"
install -m 644 "$out/classes.dex" Resources/app-labels.dex
shasum -a 256 Resources/app-labels.dex
