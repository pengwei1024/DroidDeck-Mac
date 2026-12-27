#!/bin/bash
# Developer ID distribution by default. Local builds MUST opt into ad-hoc signing.
set +x
set -euo pipefail
cd "$(dirname "$0")"
usage() {
    cat <<'HELP'
./package.sh               使用 Developer ID Application 签名并生成 ZIP
./package.sh --check       仅检查配置、证书与工具
./package.sh --notarize    签名、提交 Apple 公证、附加并验证票据、生成 ZIP
./package.sh --local       使用本机临时签名，生成独立的本地试用包
HELP
}
fail() { printf '%s\n' "$*" >&2; exit 1; }
mode=release
[[ $# -le 1 ]] || { usage; exit 2; }
case "${1:-}" in
    "") ;;
    --check) mode=check ;;
    --notarize) mode=notarize ;;
    --local) mode=local ;;
    --help|-h) usage; exit 0 ;;
    *) usage; exit 2 ;;
esac

config=build/signing.json
if [[ ! -f "$config" ]]; then
    if [[ "$mode" != local ]]; then
        fail "缺少 build/signing.json。请按 README 从示例创建本机签名配置，或用 ./build.sh 本地构建。"
    fi
    config=build/signing.json.example
fi
setting() { /usr/bin/plutil -extract "$1" raw -expect "$2" -o - "$config"; }
identity="$(setting identity string)"
runtime="$(setting hardenedRuntime bool)"
assess="$(setting gatekeeperAssess bool)"
entitlements="$(setting entitlements string)"
/usr/bin/plutil -lint "$entitlements" Resources/Info.plist >/dev/null
src="scrcpy-macos-aarch64-v5.1"
for name in adb scrcpy scrcpy-server scrcpy.png disconnected.png scrcpy.1 LICENSE; do
    [[ -s "$src/$name" ]] || fail "缺少 $src/$name，请按 README 将 scrcpy 5.1 的 macOS Apple Silicon 发行包解压到项目根目录。"
done
u2=Resources/uiautomator2
[[ -s Resources/app-labels.dex ]] || fail "缺少应用名称组件，请运行 Scripts/build-app-labels.sh。"
[[ -s "$u2/LICENSE.txt" && -s "$u2/u2.jar" ]] || fail "缺少 UIAutomator2 资源，请检查 $u2。"
[[ "$(shasum -a 256 "$u2/u2.jar" | cut -d ' ' -f 1)" == "1bd7c57fe019d0275a66b936ed5d7ea5f244d98e5e3ba3d1ccf4a14e721ef94f" ]] || fail "UIAutomator2 资源校验失败。"

# Keep the optional password out of the compiler and helper environments.
unset notary_password
notary_password=""
if [[ "$mode" == notarize ]]; then notary_password="${APPLE_APP_SPECIFIC_PASSWORD:-}"; fi
unset APPLE_APP_SPECIFIC_PASSWORD
if [[ "$mode" == local ]]; then
    sign_id="-"
    timestamp=--timestamp=none
    dest=dist
    archive=DroidDeck-local-arm64.zip
else
    if [[ -f build/apple.env ]]; then
        source build/apple.env
        if [[ "$mode" == notarize && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
            notary_password="$APPLE_APP_SPECIFIC_PASSWORD"
        fi
        unset APPLE_APP_SPECIFIC_PASSWORD
    fi
    [[ -n "${APPLE_TEAM_ID:-}" && "$identity" == *"($APPLE_TEAM_ID)" ]] || fail "请检查 build/apple.env 中的 APPLE_TEAM_ID 和签名证书是否匹配。"
    common_name="$identity"
    [[ "$common_name" == "Developer ID Application: "* ]] || common_name="Developer ID Application: $identity"
    matches=$(/usr/bin/security find-identity -v -p codesigning | /usr/bin/awk -F '"' -v cert="$common_name" '
        $2 == cert {split($1, fields, " "); print fields[2]}')
    [[ -n "$matches" ]] || fail "当前钥匙串找不到有效签名身份：$common_name
请在登录该证书的 Mac 终端运行 security find-identity -v -p codesigning，确认有配套的私钥。本次没有生成发布包。"
    [[ "$matches" != *$'\n'* ]] || fail "有多个同名有效证书。请在钥匙串中确认要使用的证书后再打包。"
    [[ "$matches" =~ ^[0-9a-fA-F]{40}$ ]] || fail "无法解析签名证书指纹。"
    sign_id="$matches"
    timestamp=--timestamp
    dest=dist/release
    archive=DroidDeck-macOS-arm64.zip
    if [[ "$mode" == notarize || "$mode" == check ]]; then
        xcrun --find notarytool >/dev/null
        xcrun --find stapler >/dev/null
        [[ -n "${APPLE_KEYCHAIN_PROFILE:-}" || -n "${APPLE_ID:-}" ]] || fail "请在 build/apple.env 配置 APPLE_ID 或 APPLE_KEYCHAIN_PROFILE。"
    fi
    if [[ "$mode" == check ]]; then
        printf '证书与配置可用：%s\n' "$common_name"
        exit 0
    fi
fi

mkdir -p .build "$dest"
stage="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/DroidDeck.app"
bin="$app/Contents"
assets="$bin/Resources/scrcpy"
mkdir -p "$bin/MacOS" "$bin/Helpers" "$assets"
if [[ ! -f .build/DroidDeck.icns || Scripts/Icon.swift -nt .build/DroidDeck.icns ]]; then
    Scripts/swiftc.sh Scripts/Icon.swift -o .build/icon
    .build/icon
fi
# Rebuild on every release so no cached development executable is distributed.
if [[ "$mode" == local && -f .build/DroidDeck && -z "$(find Sources Scripts/swiftc.sh -name '*.swift' -newer .build/DroidDeck)" && Scripts/swiftc.sh -ot .build/DroidDeck ]]; then
    install -m 755 .build/DroidDeck "$bin/MacOS/DroidDeck"
else
    if [[ "$mode" == local ]]; then
        Scripts/swiftc.sh -whole-module-optimization Sources/DroidDeck/*.swift -o .build/DroidDeck
        install -m 755 .build/DroidDeck "$bin/MacOS/DroidDeck"
    else
        Scripts/swiftc.sh -O -whole-module-optimization Sources/DroidDeck/*.swift -o "$bin/MacOS/DroidDeck"
    fi
fi
install -m 644 Resources/Info.plist "$bin/Info.plist"
install -m 644 .build/DroidDeck.icns Resources/app-labels.dex "$bin/Resources/"
install -m 644 "$src"/{scrcpy-server,scrcpy.png,disconnected.png,scrcpy.1} "$assets/"
install -m 644 "$src/LICENSE" "$assets/LICENSE.txt"
mkdir -p "$bin/Resources/uiautomator2"
install -m 644 "$u2"/{u2.jar,LICENSE.txt} "$bin/Resources/uiautomator2/"

sign=(--force --sign "$sign_id" "$timestamp")
if [[ "$runtime" == true ]]; then sign+=(--options runtime); fi
for tool in adb scrcpy; do
    install -m 755 "$src/$tool" "$bin/Helpers/$tool"
    /usr/bin/codesign "${sign[@]}" "$bin/Helpers/$tool"
done
/usr/bin/codesign "${sign[@]}" --entitlements "$entitlements" "$app"
verify_bundle() {
    /usr/bin/codesign --verify --deep --strict "$1"
    cmp Resources/app-labels.dex "$1/Contents/Resources/app-labels.dex"
    local item details
    for item in "$1" "$1/Contents/Helpers/adb" "$1/Contents/Helpers/scrcpy"; do
        details="$(/usr/bin/codesign -dv --verbose=4 "$item" 2>&1)"
        if [[ "$runtime" == true ]]; then
            [[ "$details" == *runtime* ]] || fail "Hardened Runtime 未生效：$item"
        fi
        if [[ "$mode" != local ]]; then
            printf '%s\n' "$details" | grep -Fxq "TeamIdentifier=$APPLE_TEAM_ID" || fail "签名团队不匹配：$item"
            printf '%s\n' "$details" | grep -Fxq "Authority=$common_name" || fail "证书不匹配：$item"
        fi
    done
}
verify_bundle "$app"
zip_app() { /usr/bin/ditto -c -k --keepParent --norsrc --noextattr "$app" "$1"; }
if [[ "$mode" == notarize ]]; then
    zip_app "$stage/submit.zip"
    if [[ -n "${APPLE_KEYCHAIN_PROFILE:-}" ]]; then
        auth=(--keychain-profile "$APPLE_KEYCHAIN_PROFILE")
    else
        auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID")
        if [[ -n "$notary_password" ]]; then
            auth+=(--password "$notary_password")
        else
            echo "请按 notarytool 提示输入 App 专用密码。"
        fi
    fi
    unset notary_password
    echo "正在提交 Apple 公证。"
    result="$(xcrun notarytool submit "$stage/submit.zip" "${auth[@]}" --wait --output-format json)" || { printf '%s\n' "$result" >&2; fail "公证提交失败。"; }
    unset auth
    printf '%s\n' "$result"
    status="$(printf '%s' "$result" | /usr/bin/plutil -extract status raw -o - -)"
    [[ "$status" == Accepted ]] || fail "公证未通过，未生成发布包。"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    verify_bundle "$app"
fi
if [[ "$assess" == true && "$mode" != local ]]; then
    /usr/sbin/spctl --assess --type execute --verbose=2 "$app"
fi
zip_app "$stage/$archive"
/usr/bin/ditto -x -k "$stage/$archive" "$stage/check"
verify_bundle "$stage/check/DroidDeck.app"
if [[ "$mode" == notarize ]]; then xcrun stapler validate "$stage/check/DroidDeck.app"; fi
if [[ -e "$dest/DroidDeck.app" ]]; then mv "$dest/DroidDeck.app" "$stage/previous.app"; fi
if ! mv "$app" "$dest/DroidDeck.app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest/DroidDeck.app"; fi
    fail "未能更新输出目录。"
fi
mv -f "$stage/$archive" "$dest/$archive"
printf '打包完成 (%s)\n%s/%s/DroidDeck.app\n%s/%s/%s\n' "$mode" "$PWD" "$dest" "$PWD" "$dest" "$archive"
