import Foundation

public enum CodePolicy: String, CaseIterable, Sendable {
    case stop = "Stop at code"
    case skip = "Skip code"
    case read = "Read code"
}

/// All offsets are UTF-16. The same unit is used by Accessibility,
/// system speech and the Kokoro aligner, even for text containing emoji.
public struct Passage: Sendable {
    let id: String
    let text: String
    let code: [NSRange]
    let tables: [TableLayout]

    public init(id: String, text: String, code: [NSRange] = [], tables: [TableLayout] = []) {
        self.id = id
        self.text = text
        self.code = code
        self.tables = tables
    }
}

public struct Reading: Sendable {
    public struct Source: Equatable, Sendable {
        public let id: String
        public let range: NSRange
    }

    private struct Span: Sendable {
        let start: Int
        let source: Source
    }

    public let text: String
    public let sentences: [NSRange]
    public let words: [NSRange]
    public let stoppedAtCode: Bool
    public let waitingForTable: Bool
    private var spans: [Span]

    /// Geometry may move without a new word, sentence or audio timeline.
    package mutating func remapSources(from other: Reading) -> Bool {
        guard stoppedAtCode == other.stoppedAtCode, waitingForTable == other.waitingForTable,
              text.utf16.elementsEqual(other.text.utf16) else { return false }
        spans = other.spans
        return true
    }

    /// Build a transcript from contiguous slices so skipping code and combining
    /// speakers never invalidate the mapping back into the original messages.
    public init(_ passages: [Passage], policy: CodePolicy, tables: TableOptions = .init(), streaming: Bool = false) {
        var transcript = ""
        var spans = [Span]()
        var stopped = false
        var waiting = false
        for (index, passage) in passages.enumerated() {
            let input = passage.text as NSString
            func emit(_ text: String, _ range: NSRange?) {
                if let range {
                    let source = Source(id: passage.id, range: range)
                    spans.append(Span(start: transcript.utf16.count, source: source))
                }
                transcript += text
            }
            func appendProse(_ range: NSRange) {
                guard range.length > 0 else { return }
                let slice = input.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !slice.isEmpty else { return }
                if !transcript.isEmpty { transcript += "\n\n" }
                emit(slice, input.range(of: slice, options: .literal, range: range))
            }
            // Apply the code policy first. Only narrate intact tables inside
            // an included slice, so table labels can't restore skipped code.
            func append(_ range: NSRange) {
                var start = range.location
                if tables != TableOptions() {
                    for table in passage.tables {
                        guard table.range.location >= start, NSMaxRange(table.range) <= NSMaxRange(range) else { continue }
                        appendProse(NSRange(location: start, length: table.range.location - start))
                        // A streaming table can gain rows or fill empty cells.
                        // Don't announce a count or a blank that could change.
                        if streaming, index == passages.count - 1, table.range == passage.tables.last?.range,
                           table.endsPassage(in: input) {
                            waiting = true
                            return
                        }
                        if !transcript.isEmpty { transcript += "\n\n" }
                        table.narrate(in: input, options: tables, emit: emit)
                        start = NSMaxRange(table.range)
                    }
                }
                appendProse(NSRange(location: start, length: NSMaxRange(range) - start))
            }

            var cursor = 0
            if policy != .read {
                for block in passage.code.sorted(by: { $0.location < $1.location }) {
                    guard block.length > 0, Range(block, in: passage.text) != nil else { continue }
                    append(NSRange(location: cursor, length: max(0, block.location - cursor)))
                    if policy == .stop { stopped = true; break }
                    cursor = max(cursor, NSMaxRange(block))
                }
            }
            if stopped { break }
            append(NSRange(location: cursor, length: input.length - cursor))
        }
        self.spans = spans
        text = transcript
        stoppedAtCode = stopped
        waitingForTable = waiting
        words = transcript.ranges(of: /\S+/).map { NSRange($0, in: transcript) }
        var sentences = [NSRange]()
        transcript.enumerateSubstrings(in: transcript.startIndex..., options: .bySentences) { _, range, _, _ in
            let content = transcript[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty, let trimmed = transcript.range(of: content, options: .literal, range: range) {
                sentences.append(NSRange(trimmed, in: transcript))
            }
        }
        self.sentences = sentences
    }

    public func source(for range: NSRange) -> Source? {
        // A sentence can begin with a generated label. Map its first actual
        // overlap, never the next cell if the request covers only the label.
        guard let span = spans.first(where: { $0.start + $0.source.range.length > range.location }) else { return nil }
        let overlap = NSIntersectionRange(range, NSRange(location: span.start, length: span.source.range.length))
        guard overlap.length > 0 else { return nil }
        return Source(id: span.source.id, range: NSRange(
            location: span.source.range.location + overlap.location - span.start,
            length: overlap.length))
    }

    /// Only clicks inside included source slices can seek. A click on a skipped
    /// code block or outside a selected passage must not start another passage.
    public func offset(in id: String, at location: Int) -> Int? {
        guard let span = spans.first(where: { $0.source.id == id && NSLocationInRange(location, $0.source.range) }) else {
            return nil
        }
        return span.start + location - span.source.range.location
    }

    /// Reading may grow mid-playback. Derive chunks from the requested offset,
    /// never from an index into a previous snapshot's sentence array.
    public func nextChunk(from offset: Int, limit: Int = 280) -> NSRange? {
        guard offset >= 0, limit > 0, let index = words.firstEnding(after: offset) else { return nil }
        let start = max(offset, words[index].location)
        let end = min(start + limit, NSMaxRange(words.last!))
        if let sentence = sentences.firstEnding(after: start), NSMaxRange(sentences[sentence]) <= end {
            return NSRange(location: start, length: NSMaxRange(sentences[sentence]) - start)
        }
        if let last = words.firstEnding(after: end), last > index {
            return NSRange(location: start, length: NSMaxRange(words[last - 1]) - start)
        }
        // Split a long URL/token only between composed characters.
        var stop = end
        let string = text as NSString
        if end < string.length {
            let cluster = string.rangeOfComposedCharacterSequence(at: end)
            stop = cluster.location <= start ? NSMaxRange(cluster) : cluster.location
        }
        return NSRange(location: start, length: stop - start)
    }

    public func word(at offset: Int) -> NSRange? {
        guard let index = words.firstEnding(after: offset) else { return words.last }
        return words[index]
    }

    public func sentence(at offset: Int) -> NSRange? {
        guard let index = sentences.firstEnding(after: offset) else { return sentences.last }
        return sentences[index]
    }

    public func jump(from offset: Int, by count: Int) -> Int {
        guard let index = sentences.firstEnding(after: offset) else { return 0 }
        return sentences[max(0, min(sentences.count - 1, index + count))].location
    }
}

private extension Array where Element == NSRange {
    func firstEnding(after offset: Int) -> Int? {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(self[mid]) <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo < count ? lo : nil
    }
}
