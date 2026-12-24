#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p output
KOKORO_BUNDLE="$PWD/dist/Local TTS.app/Contents/Resources/Kokoro" LOCAL_TTS_PREVIEW_DIR="$PWD/output" swift test --filter preview
if [[ "${LOCAL_TTS_MENU_PREVIEW:-0}" == 1 ]]; then
    LOCAL_TTS_MENU_PREVIEW_DIR="$PWD/output" swift test --filter captureStatusMenu
fi
