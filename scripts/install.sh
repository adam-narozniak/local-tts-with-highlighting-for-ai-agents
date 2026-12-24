#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$HOME/Applications/Local TTS.app"
if pgrep -x LocalTTS >/dev/null; then
    echo "Quit Local TTS from its waveform menu, then run this script again." >&2
    exit 1
fi
scripts/build.sh
mkdir -p "$HOME/Applications"
if [[ -e "$dest" ]]; then
    if [[ -L "$dest" || $(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist") != com.usefulfirst.local-tts-macos ]]; then
        echo "Another application already uses $dest." >&2
        exit 1
    fi
    mv "$dest" "$PWD/dist/previous-$(date +%s).app"
fi
ditto "dist/Local TTS.app" "$dest"
codesign --verify --strict "$dest"
open -g "$dest"
