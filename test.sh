#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
root="$(mktemp -d "$PWD/.build/tests.XXXXXXXX")"
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/private/a directory"
install -m 755 Tests/DroidDeckTests/FakeADB.sh "$root/adb"
touch "$root/private/.config" "$root/private/a directory/db.sqlite"
ln -s "a directory" "$root/private/link"
dd if=/dev/urandom of="$root/private/file ' with spaces; \$(test).bin" bs=1048576 count=1 2>/dev/null
cat > "$root/bin/run-as" <<'CMD'
#!/bin/sh
if [ "$1" != org.example ]; then echo 'run-as: package not debuggable' >&2; exit 1; fi
shift
cd private || exit 1
exec "$@"
CMD
cat > "$root/bin/stat" <<'CMD'
#!/bin/sh
shift 2
exec /usr/bin/stat -f '%Xp %z %m' "$@"
CMD
cat > "$root/bin/getprop" <<'CMD'
#!/bin/sh
if [ "$#" = 0 ]; then printf '[ro.model]: [abc]\n[debug.abc]: [value [z]]\n'; else cat prop; fi
CMD
cat > "$root/bin/setprop" <<'CMD'
#!/bin/sh
if [ "$1" != debug.reject ]; then printf %s "$2" > prop; fi
CMD
cat > "$root/bin/dumpsys" <<'CMD'
#!/bin/sh
echo "topResumedActivity=ActivityRecord{3 u0 org.example/.MainActivity t4}"
CMD
cat > "$root/bin/screencap" <<'CMD'
#!/bin/sh
cat screen.png
CMD
cp scrcpy-macos-aarch64-v5.1/scrcpy.png "$root/screen.png"
chmod +x "$root"/bin/*
core=(Sources/DroidDeck/{Android,Client,Storage}.swift)
app=("${core[@]}" Sources/DroidDeck/{Store,FileBrowser,WirelessProbe,WirelessForm,APKExport,ADBShell,MCPADB,MCPTransport,MCPService,MCPDevice,MCPElements,MCPTouch,MCPWatchers,MCPCatalog,MCPToolGuide,Uiautomator,MultiTouch}.swift)
Scripts/swiftc.sh "${core[@]}" Tests/DroidDeckTests/{Run,StorageTests}.swift -o "$root/tests"
"$root/tests" "$root"

Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/WirelessProbe.swift Tests/DroidDeckTests/WirelessProbeTests.swift -o "$root/wireless-probe"
"$root/wireless-probe"
Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/APKExport.swift Tests/DroidDeckTests/APKExportTests.swift -o "$root/apk-export"
"$root/apk-export"
Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/AppLabels.swift Tests/DroidDeckTests/AppLabelsTests.swift -o "$root/app-labels"
"$root/app-labels"
Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/ADBShell.swift Tests/DroidDeckTests/ADBShellTests.swift -o "$root/adb-shell"
"$root/adb-shell"
Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/MCPTransport.swift Tests/DroidDeckTests/MCPTransportTests.swift -o "$root/mcp-transport"
"$root/mcp-transport"
Scripts/swiftc.sh "${core[@]}" Sources/DroidDeck/Uiautomator.swift Tests/DroidDeckTests/UiautomatorTests.swift -o "$root/uiautomator"
"$root/uiautomator"
Scripts/swiftc.sh -whole-module-optimization "${core[@]}" Sources/DroidDeck/MultiTouch.swift Tests/DroidDeckTests/MultiTouchTests.swift -o "$root/multi-touch"
"$root/multi-touch"
for suite in MCPElements MCPTouch MCPDevice MCPWatchers MCPService WirelessForm; do
    Scripts/swiftc.sh -whole-module-optimization "${app[@]}" "Tests/DroidDeckTests/${suite}Tests.swift" -o "$root/$suite"
    "$root/$suite" "$root"
done

Scripts/swiftc.sh -whole-module-optimization "${app[@]}" Tests/DroidDeckTests/FileBrowserTests.swift -o "$root/file-browser"
"$root/file-browser" "$root"

mode=fixture
if [[ "${1:-}" == --device ]]; then
    mode=device
    [[ -x dist/DroidDeck.app/Contents/Helpers/adb ]] || ./build.sh
elif command -v ffmpeg >/dev/null; then
    ffmpeg -loglevel error -f lavfi -i color=c=blue:s=128x96:r=24 -t 1 -c:v mpeg4 "$root/test.mp4"
    cat > "$root/scrcpy" <<'CMD'
#!/bin/bash
set -eu
[[ "$1" == "--serial=ABC" ]] || exit 10
[[ "$ADB" == "$(dirname "$0")/adb" ]] || exit 11
for arg in "$@"; do
    case "$arg" in
        --record=*) cp "$(dirname "$0")/test.mp4" "${arg#--record=}" ;;
    esac
done
trap 'exit 0' INT TERM
while :; do sleep 0.2; done
CMD
    chmod +x "$root/scrcpy"
else
    echo "SKIP  未安装 ffmpeg，跳过模拟录屏。"
    exit 0
fi
Scripts/swiftc.sh -whole-module-optimization "${app[@]}" Tests/DroidDeckTests/Media.swift -o "$root/media-check"
"$root/media-check" "$root" "$mode"
