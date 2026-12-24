#!/bin/bash
# Build the complete local speech helper. The Mac app never installs packages.
set -euo pipefail

mkdir -p "${1:?Usage: Kokoro/build.sh destination}"
dest=$(cd "$1" && pwd)
cd "$(dirname "$0")"

if [[ $(uname -sm) != "Darwin arm64" ]]; then
    echo "Build the Kokoro helper on an Apple silicon Mac." >&2
    exit 1
fi

if ! cmp -s package-lock.json node_modules/.installed-lock || [[ ! -x node_modules/.bin/esbuild ]]; then
    npm ci --no-fund --no-audit --ignore-scripts --include=dev --include=optional
    cp package-lock.json node_modules/.installed-lock
fi

mkdir -p .cache "$dest/licenses" "$dest/runtime"
# Use the official standalone binary even when the build host uses Homebrew.
nodeDist=node-v24.15.0-darwin-arm64
archive=.cache/$nodeDist.tar.gz
sha=372331b969779ab5d15b949884fc6eaf88d5afe87bde8ba881d6400b9100ffc4
if ! echo "$sha  $archive" | shasum -a 256 -c --status 2>/dev/null; then
    curl -fsSL --proto '=https' --retry 3 "https://nodejs.org/dist/v24.15.0/$nodeDist.tar.gz" -o "$archive"
    echo "$sha  $archive" | shasum -a 256 -c
fi
tar -xzf "$archive" -C .cache "$nodeDist/bin/node" "$nodeDist/LICENSE"
cp ".cache/$nodeDist/bin/node" "$dest/node"
cp ".cache/$nodeDist/LICENSE" "$dest/licenses/NODE-LICENSE"
cp node_modules/kokoro-js/LICENSE "$dest/licenses/KOKORO-LICENSE"
cp node_modules/phonemizer/LICENSE "$dest/licenses/PHONEMIZER-LICENSE"
cp licenses/*.txt "$dest/licenses"

# The ONNX binding resolves its native library relative to the JS bundle.
bindings=bin/napi-v6/darwin/arm64
mkdir -p "$dest/$bindings"
cp node_modules/onnxruntime-node/$bindings/{onnxruntime_binding.node,libonnxruntime.1.dylib} "$dest/$bindings/"
node_modules/.bin/esbuild synthesize.mjs --platform=node --format=cjs --bundle \
    --define:process.platform='"darwin"' --define:process.arch='"arm64"' \
    --outfile="$dest/runtime/helper.cjs"
cp offline.cjs "$dest/synthesize.cjs"
echo 'require("./runtime/helper.cjs")' >> "$dest/synthesize.cjs"
cp word-aligner.onnx "$dest"
node assets.mjs "$dest"
