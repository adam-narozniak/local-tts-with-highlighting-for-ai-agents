# Kokoro speech helper

The app starts a private child process over two pipes. Speech runs locally
using a bundled Node binary, ONNX Runtime CPU and the English Kokoro voices.
There is no listener, no runtime setup and no speech history on disk.
The entry point sets [ORT_DISABLE_TELEMETRY](https://github.com/microsoft/onnxruntime/blob/v1.30.0/onnxruntime/core/platform/telemetry_environment.h)
before loading the native library. Use the entry point when testing.

## Build and test

On an Apple silicon Mac with Node 22.12 or later and npm, run these commands
from this folder. The app build invokes the same builder with a bundle path.

```sh
./build.sh .cache/bundle
npm test
npm run test:bundle
```

The first build runs `npm ci --ignore-scripts`, downloads the standalone
Apple silicon Node binary from nodejs.org and fetches the FP32 weights
(326 MB) and tokenizer from Hugging Face. English voices come from the
kokoro-js package when their SHA-256 digests match the pinned files.
Missing assets use the pinned Hugging Face revision. Keep `.cache/` for
subsequent builds. The helper adds about 510 MB to the app. A local
installation of Node is only needed to build and run developer tests.

The second test command exercises the actual packaged executable, WAV
data and word offsets without playing sound. Set `KOKORO_BUNDLE` to test
a different destination, for example the helper in a signed app.

## Pipe contract

Run `node synthesize.cjs` using the executable and script in the bundle.
Write one UTF-8 JSON object per line. The helper answers in order and
reuses both models until the input pipe closes.

```json
{"id":7,"text":"😀 Hello!","voice":"af_heart"}
```

Pass short sentences, preferably under 300 UTF-16 code units. The helper
rejects inputs over 1,024 units. A successful response contains the same
integer `id`, a base64 `audio` string (mono 16-bit PCM WAV at 24 kHz) and
`words`. Each word has a UTF-16 `location` and `length` relative to the
original input. In the example, “Hello” begins at offset 3. Use `start`
for seeking and `highlightStart` for word changes. These times and `end` use seconds
on the generated audio clock. Speed changes are applied in the player.

The optional boolean `shortPauses` defaults to false. When true, the
helper examines 5 ms windows at a −70 dBFS RMS threshold after aligning
the complete passage. It preserves 80 ms before sound and 140 ms after
sound when available, cutting at most 300 ms from each edge. Interior
pauses are unchanged. Timings use the shortened WAV's clock.

When every part of a passage produces zero speech tokens, the helper
returns `{"id":7,"skipped":"noPhonemes"}`. Advance past that passage
without playing audio. Symbols such as `+` can produce audio with an
empty `words` array and should still play.

An error response has `id` and `error` only. Malformed input uses ID −1.

## Provenance

The speech preprocessing, graph corrections, timing projection, V2-A model
and corresponding graph tests derive from
[Local TTS with Highlighting](https://github.com/adam-narozniak/local-tts-with-highlighting)
(`v0.1.0`). The builder applies the graph
changes to the verified original once per build. Only the native ONNX runtime
ships. The web package provides the build-time protobuf schema. The helper
implements the pinned English tokenizer directly and tests pronunciation
against kokoro-js. When changing a dependency or model, review
`model.json`, the graph and alignment tests, `licenses/manifest.json`, and
`licenses/SOURCE.txt`. See [docs/licensing.md](../docs/licensing.md) and
[docs/espeak-provenance.md](../docs/espeak-provenance.md) for distribution
notices and provenance details.
