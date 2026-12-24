import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { join, resolve } from "node:path";
import { runInNewContext } from "node:vm";
import manifest from "../model.json" with { type: "json" };

const directory = resolve(process.env.KOKORO_BUNDLE || ".cache/bundle");

test("the helper opts out of telemetry before loading native code", () => {
  const process = { env: {} };
  const entry = readFileSync(join(directory, "synthesize.cjs"), "utf8");
  let optedOutAtLoad;
  runInNewContext(entry, {
    process, require() { optedOutAtLoad = process.env.ORT_DISABLE_TELEMETRY; }
  });
  assert.equal(optedOutAtLoad, "1");
});

test("every advertised voice matches its pinned hash", () => {
  const voices = JSON.parse(readFileSync(join(directory, "voices.json")));
  assert.deepEqual(voices, manifest.voices);
  for (const { id } of voices) {
    const path = "voices/" + id + ".bin";
    assert.equal(createHash("sha256").update(readFileSync(join(directory, path))).digest("hex"),
      manifest.files.find(file => file.path === path).sha256);
  }
});

function runHelper(input) {
  const child = spawnSync(join(directory, "node"), [join(directory, "synthesize.cjs")], {
    cwd: "/", env: {}, encoding: "utf8", timeout: 60_000, maxBuffer: 8 * 1024 * 1024, input
  });
  assert.equal(child.status, 0, child.stderr);
  assert.equal(child.stderr, "");
  return child.stdout;
}

test("a silent separator skips only its own passage and preserves pronounceable symbols", () => {
  const passages = ["·", "•", "\uFFFC", "+", "Trail report · Route map"];
  const input = passages.map((text, id) => JSON.stringify({ id, text, voice: "af_heart" })).join("\n");
  const replies = runHelper(input + "\n").trim().split("\n").map(line => JSON.parse(line));
  assert.deepEqual(replies.map(r => r.id), [0, 1, 2, 3, 4]);
  for (const id of [0, 1, 2]) {
    assert.deepEqual(replies[id], { id, skipped: "noPhonemes" });
  }
  assert.deepEqual(replies[3].words, []);
  assert.ok(Buffer.from(replies[3].audio, "base64").length > 44);
  assert.deepEqual(replies[4].words.map(w => passages[4].slice(w.location, w.location + w.length)),
    ["Trail", "report", "Route", "map"]);
});

test("short pauses require an explicit true and keep words aligned to the shorter WAV", () => {
  const text = "Move the plant.";
  const input = [undefined, true, false, "true"].map((shortPauses, id) =>
    JSON.stringify({ id, voice: "af_heart", text, shortPauses })).join("\n");
  const clips = runHelper(input + "\n").trim().split("\n").map(line => {
    const { audio, words } = JSON.parse(line);
    const wav = Buffer.from(audio, "base64");
    assert.equal(wav.readUInt32LE(40), wav.length - 44);
    return { words, duration: (wav.length - 44) / 48000 };
  });
  const [original, short, off, nonBoolean] = clips;
  assert.equal(off.duration, original.duration);
  assert.equal(nonBoolean.duration, original.duration);
  const removed = original.duration - short.duration;
  assert.ok(removed > 0.3 && removed <= 0.6);
  const ranges = clip => clip.words.map(({ location, length }) => [location, length]);
  assert.deepEqual(ranges(short), ranges(original));

  // Separate inferences introduce small variations in the predicted word times.
  const shift = original.words[0].start - short.words[0].start;
  assert.ok(shift > 0.1 && shift < removed);
  for (const [i, word] of short.words.entries()) {
    assert.ok(word.start >= (short.words[i - 1]?.start ?? 0));
    assert.ok(word.highlightStart >= word.start && word.highlightStart < short.duration);
    assert.ok(word.end >= word.start && word.end <= short.duration);
    for (const key of ["start", "highlightStart", "end"]) {
      assert.ok(Math.abs(original.words[i][key] - word[key] - shift) < 0.03);
    }
  }
});

test("one offline helper handles malformed input, US and UK speech without logging passages", () => {
  const messages = [
    { id: 1, voice: "../bad", text: "PRIVATE" },
    { id: 2, voice: "af_heart", text: "😀 Read my test file." },
    { id: 3, voice: "bf_alice", text: "I paid $12.30." }
  ];
  const output = runHelper("bad JSON\n" + messages.map(message => JSON.stringify(message)).join("\n") + "\n");
  const replies = output.trim().split("\n").map(line => JSON.parse(line));
  assert.deepEqual(replies.map(r => r.id), [-1, 1, 2, 3]);
  assert.ok(replies[0].error && replies[1].error);
  assert.ok(!output.includes("PRIVATE"));
  for (const { id, words, audio } of replies.slice(2)) {
    const wav = Buffer.from(audio, "base64");
    assert.equal(wav.toString("ascii", 0, 4), "RIFF");
    assert.equal(wav.readUInt16LE(22), 1);
    assert.equal(wav.readUInt32LE(24), 24000);
    assert.equal(wav.readUInt16LE(34), 16);
    assert.equal(wav.readUInt32LE(40), wav.length - 44);
    const duration = (wav.length - 44) / 48000;
    assert.ok(duration > 0.5);
    assert.ok(new Int16Array(wav.buffer, wav.byteOffset + 44).some(sample => Math.abs(sample) > 1024));
    const text = messages[id - 1].text;
    assert.deepEqual(words.map(w => text.slice(w.location, w.location + w.length)),
      id === 2 ? ["Read", "my", "test", "file"] : ["I", "paid", "12.30"]);
    assert.ok(words.some(w => w.highlightStart > w.start), "V2-A refinement is active");
    for (const [index, word] of words.entries()) {
      assert.ok(word.start >= (words[index - 1]?.start ?? 0));
      assert.ok(word.highlightStart >= word.start && word.highlightStart <= duration);
      assert.ok(word.end >= word.start && word.end <= duration);
    }
  }
});
