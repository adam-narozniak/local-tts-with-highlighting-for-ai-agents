# Licensing and distribution

## Project license

**Adam Narożniak** licenses the original project code, documentation and
[V2-A word aligner weights](word-aligner.md) under **GPL-3.0-or-later**.
[COPYRIGHT.txt](../COPYRIGHT.txt) contains the grant and warranty disclaimer.
[LICENSE](../LICENSE) contains the unmodified GPL v3 text. Third-party
dependencies, models, voices, quoted fixtures and artwork keep their original
terms.

The macOS app is distributed free of charge outside the Mac App Store using
Apple Developer ID signing and notarization. Recipients receive the license
rights and source information required by GPL-3.0-or-later and may inspect,
modify and redistribute the covered program under the GPL. See
[GPL sections 1, 4–6](https://www.gnu.org/licenses/gpl-3.0.en.html) and the
[Apache compatibility explanation](https://apache.org/licenses/GPL-compatibility.html).

## What each app build includes

Every packaged `Local TTS.app` includes `LICENSE.txt`, `COPYRIGHT.txt`,
`THIRD-PARTY-NOTICES.txt` and `Kokoro/licenses/SOURCE.txt`, all reachable from
**Settings → About** and inside `Local TTS.app/Contents/Resources/`.

`scripts/assemble-licenses.mjs` verifies the pinned dependency versions and
SHA-256 hashes recorded in [Kokoro/licenses/manifest.json](../Kokoro/licenses/manifest.json)
before generating `THIRD-PARTY-NOTICES.txt` and stamping the release tag URL
into `SOURCE.txt`. An unreviewed dependency upgrade or altered notice file
stops the build.

Bundled third-party components:

| Component | Declared terms |
| --- | --- |
| [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/tree/2.11.1) | MIT with bundled BSD-2-Clause, MIT and zlib external notices (`SPARKLE-LICENSE.txt`) |
| [Node.js 24.15.0](https://nodejs.org/dist/v24.15.0/) (Apple silicon binary) | MIT and bundled runtime notices (`NODE-LICENSE`) |
| [Microsoft ONNX Runtime 1.30.0](https://github.com/microsoft/onnxruntime/tree/v1.30.0) (`onnxruntime-node`) | MIT with complete upstream `ThirdPartyNotices.txt` |
| [`kokoro-js` 1.2.1](https://registry.npmjs.org/kokoro-js/-/kokoro-js-1.2.1.tgz) | Apache-2.0 (`KOKORO-LICENSE`) |
| [Kokoro-82M-v1.0-ONNX](https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX/tree/1939ad2a8e416c0acfeecc08a694d14ef25f2231) (FP32 model & 28 English voices) | Apache-2.0; build-time graph edits are documented in `SOURCE.txt` and `Kokoro/speech/kokoro-model.mjs` |
| [`phonemizer` 1.2.1](https://github.com/xenova/phonemizer.js/tree/6835144b7ee9043129222549c1ed2f6a27216278) wrapper | Apache-2.0; does not replace embedded eSpeak NG terms |
| eSpeak NG engine and data embedded in `phonemizer` | GPL-3.0-or-later, [native revision inferred](espeak-provenance.md) |

## Bundled word aligner

Builds copy [Kokoro/word-aligner.onnx](../Kokoro/word-aligner.onnx) directly
into the speech helper and verify its SHA-256 digest against the manifest.
See the [V2-A model card](word-aligner.md) for training sources, evaluation
and limitations. Its training and evaluation repository is maintained
separately; inference and feature projection live in
[Kokoro/speech/kokoro-word-aligner.mjs](../Kokoro/speech/kokoro-word-aligner.mjs).

## Dependency origin and source access

The speech helper uses the published `phonemizer@1.2.1` package from
[xenova/phonemizer.js](https://github.com/xenova/phonemizer.js/tree/6835144b7ee9043129222549c1ed2f6a27216278).
The [source investigation](espeak-provenance.md) is closed for this package
version, matching the approach used in
[Local TTS with Highlighting](https://github.com/adam-narozniak/local-tts-with-highlighting).
Keep the inferred eSpeak NG and Emscripten source references clearly labeled in
`SOURCE.txt` and `THIRD-PARTY-NOTICES.txt`.

The [public repository](https://github.com/adam-narozniak/local-tts-with-highlighting-for-ai-agents)
contains the full application source, Swift package manifest, Kokoro lockfile,
build scripts and [release instructions](release.md). Each tagged GitHub
Release pairs the notarized `.dmg` with its matching tagged source archive.
