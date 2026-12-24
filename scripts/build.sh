#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Local TTS.app"
contents="$app/Contents"
resources="$contents/Resources"
frameworks="$contents/Frameworks"

if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo "Build Local TTS on an Apple silicon Mac." >&2
    exit 1
fi

swift build -c release
rm -rf "$app"
mkdir -p "$resources" "$contents/MacOS" "$frameworks"

cp Resources/Info.plist "$contents/Info.plist"
if [[ -n "${APP_VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$contents/Info.plist"
fi
if [[ -n "${APP_BUILD:-}" ]]; then
    plutil -replace CFBundleVersion -string "$APP_BUILD" "$contents/Info.plist"
fi
if [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]]; then
    plutil -replace SUPublicEDKey -string "$SPARKLE_PUBLIC_KEY" "$contents/Info.plist"
fi
version=$(plutil -extract CFBundleShortVersionString raw "$contents/Info.plist")

cp LICENSE "$resources/LICENSE.txt"
cp COPYRIGHT.txt "$resources/COPYRIGHT.txt"
cp .build/release/LocalTTS "$contents/MacOS/LocalTTS"

sparkle_src=""
for candidate in \
    ".build/arm64-apple-macosx/release/Sparkle.framework" \
    ".build/release/Sparkle.framework" \
    ".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"; do
    if [[ -d "$candidate" ]]; then
        sparkle_src="$candidate"
        break
    fi
done
if [[ -z "$sparkle_src" ]]; then
    echo "Could not locate Sparkle.framework after swift build." >&2
    exit 1
fi
ditto "$sparkle_src" "$frameworks/Sparkle.framework"

# Strip any developer build-directory rpaths and point at Contents/Frameworks.
while IFS= read -r rpath; do
    [[ -n "$rpath" ]] || continue
    case "$rpath" in
        @executable_path/../Frameworks|/usr/lib/swift) ;;
        *) install_name_tool -delete_rpath "$rpath" "$contents/MacOS/LocalTTS" ;;
    esac
done < <(otool -l "$contents/MacOS/LocalTTS" | awk '/cmd LC_RPATH/{flag=1;next} flag && /path /{print $2; flag=0}')
if ! otool -l "$contents/MacOS/LocalTTS" | grep -Fq "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$contents/MacOS/LocalTTS"
fi

swift scripts/icon.swift .build/LocalTTS.iconset
iconutil -c icns .build/LocalTTS.iconset -o "$resources/LocalTTS.icns"
Kokoro/build.sh "$resources/Kokoro"
node scripts/assemble-licenses.mjs --version "$version" --out "$resources"

# A stable certificate lets macOS keep Accessibility permission across upgrades.
# Keep the local identity out of source control.
identity=${SIGNING_IDENTITY:-}
if [[ -z "$identity" && -f .signing-identity ]]; then
    identity=$(cat .signing-identity)
fi
if [[ -z "$identity" ]]; then
    echo "Using an ad-hoc signature. Rebuilding can invalidate Accessibility permission." >&2
    identity=-
fi

is_developer_id=0
if [[ "$identity" == *"Developer ID Application"* ]]; then
    is_developer_id=1
elif [[ "$identity" != "-" ]]; then
    if security find-identity -v -p codesigning | grep -F "$identity" | grep -Fq "Developer ID Application"; then
        is_developer_id=1
    fi
fi

hardened=${HARDENED_RUNTIME:-$is_developer_id}
if [[ "$hardened" == 1 && "$identity" == "-" ]]; then
    echo "Hardened Runtime requires a real signing identity (ad-hoc signatures fail Library Validation for onnxruntime_binding.node)." >&2
    exit 1
fi
sign_args=(--force --sign "$identity")
if [[ "$hardened" == 1 ]]; then
    sign_args+=(--options runtime)
fi
if [[ "$is_developer_id" == 1 || "${SIGN_TIMESTAMP:-0}" == 1 ]]; then
    sign_args+=(--timestamp)
else
    sign_args+=(--timestamp=none)
fi

sign_item() {
    local target=$1
    shift
    codesign "${sign_args[@]}" "$@" "$target"
}

# Sign nested binaries bottom-up so Hardened Runtime, Library Validation, and
# Apple notarization validate every executable and framework component.
kokoro_bindings="$resources/Kokoro/bin/napi-v6/darwin/arm64"
sign_item "$kokoro_bindings/libonnxruntime.1.dylib"
sign_item "$kokoro_bindings/onnxruntime_binding.node"
if [[ "$hardened" == 1 ]]; then
    sign_item "$resources/Kokoro/node" --entitlements Resources/KokoroNode.entitlements
else
    sign_item "$resources/Kokoro/node"
fi

sparkle="$frameworks/Sparkle.framework"
sign_item "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign_item "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign_item "$sparkle/Versions/B/Autoupdate"
sign_item "$sparkle/Versions/B/Updater.app"
sign_item "$sparkle"

sign_item "$app"
codesign --verify --deep --strict "$app"
echo "$app"
