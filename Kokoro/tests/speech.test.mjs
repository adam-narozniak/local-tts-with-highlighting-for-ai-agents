import "../offline.cjs";
import assert from "node:assert/strict";
import test from "node:test";
import { KokoroTTS } from "kokoro-js";
import { generateKokoroUtterances, KokoroTokenLimitError } from "../speech/kokoro-utterances.mjs";
import { prepareSpeechText } from "../speech/speech-preparation.js";
import { pronounce } from "../speech/kokoro-timing.mjs";
import { wordRangesFromText } from "../speech/tokenization.mjs";
import manifest from "../model.json" with { type: "json" };

test("pronunciation matches kokoro-js for both English dialects", async () => {
  // Capture upstream phones just before tokenization, without loading the model.
  const oracle = new KokoroTTS(null, phones => ({ input_ids: phones }));
  oracle.generate_from_ids = async phones => phones;
  assert.deepEqual(Object.keys(oracle.voices).sort(), manifest.voices.map(voice => voice.id).sort());
  for (const [voice, language] of [["af_heart", "en-us"], ["bf_alice", "en"]]) {
    for (const sentence of [
      "Dr. Jones spent $12.30 (at 9:05) back in 1984.",
      "Here's what changed — see index.js, README.md, and our 3–4 examples.",
      "It's “Kokoro,” isn't it? Yes! One hundred and ninety.",
    ]) {
      const prepared = prepareSpeechText(sentence);
      assert.equal(await pronounce(prepared, language), await oracle.generate(prepared, { voice }));
    }
  }
});

test("split retries retain original UTF-16 offsets including repeated words", async () => {
  const text = "😀 Go,   go, go! Go.  🚀 Let's head home.";
  const parts = [];
  await generateKokoroUtterances(text, (part, offset) => {
    if (part.length > 10) throw new KokoroTokenLimitError();
    assert.equal(text.slice(offset, offset + part.length), part);
    assert.ok(part.isWellFormed());
    parts.push(...wordRangesFromText(part).map(({ start }) => start + offset));
  });
  assert.deepEqual(parts, wordRangesFromText(text).map(({ start }) => start));
});

test("read filenames aloud while maintaining the original display ranges", () => {
  const text = "See index.js and https://example.com.";
  assert.equal(prepareSpeechText(text), "See index dot J S and https://example.com.");
  assert.deepEqual(wordRangesFromText(text).slice(1, 3), [
    { text: "index", start: 4, end: 9 }, { text: "js", start: 10, end: 12 }
  ]);
});
