const WORD_PATTERN_SOURCE = String.raw`[\p{L}\p{N}]*\p{N}(?:[.,]\p{N}+)+(?:['\u2019\u2010-\u2013&+-][\p{L}\p{N}]+)*|(?<!\S)\.{1,2}(?!\S)|(?<=["'\u2018\u201c])\.{1,2}(?=["'\u2019\u201d])|[\p{L}\p{N}]+(?:['\u2019\u2010-\u2013&+-][\p{L}\p{N}]+)*`;
export function wordRangesFromText(text) {
  return [...String(text || "").matchAll(new RegExp(WORD_PATTERN_SOURCE, "gu"))].map(match => ({
    text: match[0],
    start: match.index,
    end: match.index + match[0].length
  }));
}
