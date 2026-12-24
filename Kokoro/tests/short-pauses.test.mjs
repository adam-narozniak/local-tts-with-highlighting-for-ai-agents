import assert from "node:assert/strict";
import test from "node:test";
import { shortenPauses } from "../speech/short-pauses.mjs";
import { encodeWav } from "../speech/wav-encoder.mjs";

const sampleRate = 24_000;
const samples = ms => ms * 24;

test("trim quiet edges once, preserving quiet consonants and the entire internal pause", () => {
  const waveform = new Float32Array(samples(1000)).fill(0.0001); // -80 dBFS
  waveform.fill(0.0004, samples(250), samples(255)); // above -70 dBFS
  waveform.fill(0.3, samples(350), samples(395));
  waveform.fill(-0.2, samples(625), samples(650));
  waveform.fill(-0.0004, samples(695), samples(700));
  const words = [
    { location: 3, length: 2, start: 0.24, highlightStart: 0.26, end: 0.39 },
    { location: 8, length: 2, start: 0.62, highlightStart: 0.63, end: 0.7 }
  ];
  const clip = shortenPauses(waveform, words, sampleRate);
  assert.deepEqual(clip.waveform, waveform.slice(samples(170), samples(840)));
  assert.deepEqual(clip.words, words.map(word => ({
    ...word, start: word.start - 0.17, highlightStart: word.highlightStart - 0.17, end: word.end - 0.17
  })));
});

test("limit each cut to 300 ms and keep edge timings on the new playable clock", () => {
  const waveform = new Float32Array(samples(1500));
  waveform.fill(0.5, samples(600), samples(750));
  const words = [
    { start: 0, highlightStart: 0.1, end: 0.2 },
    { start: 0.5, highlightStart: 0.6, end: 0.8 },
    { start: 1.25, highlightStart: 1.3, end: 1.5 }
  ];
  const clip = shortenPauses(waveform, words, sampleRate);
  assert.deepEqual(clip.waveform, waveform.slice(samples(300), samples(1200)));
  assert.deepEqual(clip.words[0], { start: 0, highlightStart: 0, end: 0 });
  const lastSample = (samples(900) - 1) / sampleRate;
  assert.deepEqual(clip.words[2], { start: lastSample, highlightStart: lastSample, end: 0.9 });
  assert.ok(clip.words[0].start < clip.words[1].start && clip.words[1].start < clip.words[2].start);
});

test("do not require word timings for a pronounceable symbol or discard a partial last window", () => {
  const waveform = new Float32Array(samples(400) + 1);
  waveform[waveform.length - 1] = 0.001;
  const clip = shortenPauses(waveform, [], sampleRate);
  assert.deepEqual(clip.waveform, waveform.slice(samples(300)));
  assert.deepEqual(clip.words, []);
});

test("silent, short and already tight clips are unchanged", () => {
  const words = [{ start: 0, highlightStart: 0, end: 0.1 }];
  for (const waveform of [
    new Float32Array(samples(900)),
    new Float32Array(samples(200)).fill(1, samples(190)),
    new Float32Array(samples(500)).fill(1, samples(80), samples(360))
  ]) {
    const clip = shortenPauses(waveform, words, sampleRate);
    assert.equal(clip.waveform, waveform);
    assert.equal(clip.words, words);
  }
});

test("a corrupt edge sample still fails WAV validation", () => {
  const waveform = new Float32Array(samples(1000));
  waveform[0] = NaN;
  waveform.fill(0.5, samples(500), samples(600));
  const clip = shortenPauses(waveform, [], sampleRate);
  assert.throws(() => encodeWav(clip.waveform, sampleRate), /non-finite/);
});
