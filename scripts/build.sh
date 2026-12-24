#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/dist/Local TTS.app"
contents="$app/Contents"
resources="$contents/Resources"

swift build -c release
mkdir -p "$resources" "$contents/MacOS"
cp Resources/Info.plist "$contents"
cp LICENSE "$resources/LICENSE.txt"
cp COPYRIGHT.txt "$resources"
cp .build/release/LocalTTS "$contents/MacOS"
swift scripts/icon.swift .build/LocalTTS.iconset
iconutil -c icns .build/LocalTTS.iconset -o "$resources/LocalTTS.icns"
Kokoro/build.sh "$resources/Kokoro"

# A stable development certificate lets macOS recognize subsequent builds.
# Keep the local identity out of source control.
identity=${SIGNING_IDENTITY:-}
if [[ -z "$identity" && -f .signing-identity ]]; then
    identity=$(cat .signing-identity)
fi
if [[ -z "$identity" ]]; then
    echo "Using an ad-hoc signature. Rebuilding can invalidate Accessibility permission." >&2
    identity=-
fi
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict "$app"
echo "$app"
