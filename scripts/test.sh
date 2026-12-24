#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export KOKORO_BUNDLE="$PWD/dist/Local TTS.app/Contents/Resources/Kokoro"
if [[ ! -x "$KOKORO_BUNDLE/node" ]]; then
    scripts/build.sh
fi
node scripts/assemble-licenses.mjs --check
node scripts/audit-release.mjs --app "$PWD/dist/Local TTS.app"
# Main-actor speech setup and WindowServer checks can starve the cursor
# tests' event loop. Give each test its own time window at the same deadlines.
LOCAL_TTS_SPEECH_TEST=1 swift test --no-parallel
# AppKit runs a nested tracking loop during mouseDown. Keep that event
# queue separate from the async speech and live Accessibility tests.
LOCAL_TTS_NATIVE_INPUT_TEST=1 swift test --filter messageButtonTracksItsEntirePanel
cd Kokoro
npm test
npm run test:bundle
