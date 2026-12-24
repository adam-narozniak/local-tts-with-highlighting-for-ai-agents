// Look for sound at -70 dBFS RMS in 5 ms windows. Keep a margin for quiet
// consonants and natural pauses, even when the aligner finds no words.
const minimumMeanSquare = 10 ** (-70 / 10);

export function shortenPauses(waveform, words, sampleRate) {
  const samples = ms => Math.round(sampleRate * ms / 1000);
  const window = Math.max(1, samples(5));
  const lead = samples(80), tail = samples(140), cap = samples(300);
  if (waveform.length <= lead + tail) return { waveform, words };

  let first = waveform.length, last = 0;
  for (let start = 0; start < waveform.length; start += window) {
    const end = Math.min(start + window, waveform.length);
    let power = 0;
    for (let i = start; i < end; i++) power += waveform[i] * waveform[i];
    // Non-finite samples must reach the WAV encoder's validation.
    if (power < minimumMeanSquare * (end - start)) continue;
    first = Math.min(first, start);
    last = end;
  }
  if (!last) return { waveform, words };

  const cut = (quiet, keep) => Math.min(cap, Math.max(0, quiet - keep));
  const frontCut = cut(first, lead), backCut = cut(waveform.length - last, tail);
  if (!frontCut && !backCut) return { waveform, words };

  // Shift every timing by the same number of samples. A seek or highlight
  // must still point to a playable sample, but an end can equal the duration.
  const trimmed = waveform.subarray(frontCut, waveform.length - backCut);
  const shift = frontCut / sampleRate;
  const duration = trimmed.length / sampleRate;
  const lastSample = (trimmed.length - 1) / sampleRate;
  const rebase = (time, limit = lastSample) => Math.min(limit, Math.max(0, time - shift));
  return {
    waveform: trimmed,
    words: words.map(word => ({
      ...word,
      start: rebase(word.start),
      highlightStart: rebase(word.highlightStart),
      end: rebase(word.end, duration)
    }))
  };
}
