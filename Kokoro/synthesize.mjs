import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { createInterface } from "node:readline";
import { once } from "node:events";
import { InferenceSession, Tensor } from "onnxruntime-node";
import { DURATION_OUTPUT, CONT_DUR_OUTPUT, F0_OUTPUT, N_OUTPUT } from "./speech/output-names.mjs";
import { prepareSpeechText } from "./speech/speech-preparation.js";
import { wordRangesFromText } from "./speech/tokenization.mjs";
import { durationWordTimingsWithMetadata, pronounce } from "./speech/kokoro-timing.mjs";
import { generateKokoroUtterances, KokoroTokenLimitError } from "./speech/kokoro-utterances.mjs";
import { refineWordTimingsWithModel } from "./speech/kokoro-word-aligner.mjs";
import { shortenPauses } from "./speech/short-pauses.mjs";
import { encodeWav } from "./speech/wav-encoder.mjs";

const root = dirname(process.argv[1]);
const voices = JSON.parse(readFileSync(join(root, "voices.json")));
const { model: { vocab } } = JSON.parse(readFileSync(join(root, "tokenizer.json")));
const sampleRate = 24_000;

async function session(file, threads) {
  return InferenceSession.create(join(root, file), {
    executionProviders: ["cpu"], intraOpNumThreads: threads, logSeverityLevel: 3,
    extra: { session: { "intra_op.allow_spinning": "0" } }
  });
}

async function synthesize({ model, aligner }, text, voice, shortPauses) {
  const language = voice.language === "en-US" ? "en-us" : "en";
  const pack = readFileSync(join(root, "voices", voice.id + ".bin"));
  const samples = [], words = [];
  let sampleCount = 0;
  await generateKokoroUtterances(text, async (part, offset) => {
    const spoken = prepareSpeechText(part);
    const phones = await pronounce(spoken, language);
    // The pinned tokenizer drops unknown characters and adds $ on both ends.
    const ids = [0, ...Array.from(phones, ch => vocab[ch]).filter(id => id !== undefined), 0];
    if (ids.length > 512) throw new KokoroTokenLimitError();
    if (ids.length === 2) return;

    const styleIndex = 256 * Math.min(ids.length - 2, 509);
    const style = new Float32Array(pack.buffer, pack.byteOffset + 4 * styleIndex, 256);
    const output = await model.run({
      input_ids: new Tensor("int64", BigInt64Array.from(ids, BigInt), [1, ids.length]),
      style: new Tensor("float32", style, [1, 256]),
      speed: new Tensor("float32", [1], [1])
    });
    const audio = output.waveform.data;
    const durations = output[DURATION_OUTPUT].data;
    const seconds = audio.length / sampleRate;
    const { timings, wordMeta } = await durationWordTimingsWithMetadata(
      part, phones, durations, ids, vocab, 0, spoken, language
    );
    const aligned = await refineWordTimingsWithModel(timings, wordMeta, audio, {
      inputIds: ids, durations, contDurations: output[CONT_DUR_OUTPUT].data,
      f0Track: output[F0_OUTPUT].data, nTrack: output[N_OUTPUT].data,
      session: aligner, TensorCtor: Tensor
    }) ?? timings;
    const ranges = wordRangesFromText(part);
    const baseTime = sampleCount / sampleRate;
    ranges.forEach((range, i) => {
      // Proportional timing is a last resort for non-phonetic input.
      const timing = aligned[i];
      const start = timing?.start ?? seconds * i / ranges.length;
      words.push({
        location: offset + range.start, length: range.end - range.start,
        start: baseTime + start,
        highlightStart: baseTime + (timing?.highlightStart ?? start),
        end: baseTime + (timing?.end ?? seconds * (i + 1) / ranges.length)
      });
    });
    samples.push(audio);
    sampleCount += audio.length;
  });
  // A separator between link labels can be a whole passage. Only skip
  // when every part had no input tokens. A failed model is still an error.
  if (!samples.length) return { skipped: "noPhonemes" };
  if (!sampleCount) throw new Error("Empty waveform");
  const waveform = new Float32Array(sampleCount);
  let cursor = 0;
  for (const chunk of samples) {
    waveform.set(chunk, cursor);
    cursor += chunk.length;
  }
  // Trim once after joining the parts so token-limit splits keep their pauses.
  const clip = shortPauses ? shortenPauses(waveform, words, sampleRate) : { waveform, words };
  return { audio: Buffer.from(encodeWav(clip.waveform, sampleRate)).toString("base64"), words: clip.words };
}

// Keep requests sequential. A process lives for multiple chunks, and neither
// source text nor filenames derived from the text are written to disk or logs.
async function serve() {
  let engine;
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of input) {
    let id = -1, response;
    try {
      const request = JSON.parse(line);
      if (!Number.isSafeInteger(request.id)) throw new Error("Invalid id");
      id = request.id;
      const voice = voices.find(v => v.id === request.voice);
      if (!voice || typeof request.text !== "string" || !request.text.trim() || request.text.length > 1024) {
        response = { id, error: "Invalid voice or passage." };
      } else {
        engine ??= { model: await session("model.onnx", 4), aligner: await session("word-aligner.onnx", 1) };
        response = { id, ...await synthesize(engine, request.text, voice, request.shortPauses === true) };
      }
    } catch {
      response = { id, error: "Kokoro could not read this passage." };
    }
    if (!process.stdout.write(JSON.stringify(response) + "\n")) await once(process.stdout, "drain");
  }
}

serve().catch(() => { process.exitCode = 1; });
