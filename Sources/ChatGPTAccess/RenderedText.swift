import Foundation

/// A snapshot of the glyphs ChatGPT reports for a single source run.
/// Multi-line AXBoundsForRange returns an enclosing rectangle, including
/// blank space beside indented or short lines. Only union words on the
/// same baseline. All offsets are UTF-16 offsets in the original run.
struct RenderedText {
    private struct Fragment {
        let start: Int
        let box: CGRect
    }

    private struct Line {
        var box: CGRect
        var fragments: [Fragment]
    }

    private var lines: [Line] = []
    private var wraps = false

    var rectangles: [CGRect] { lines.map(\.box) }

    /// The caller has already checked the enclosing Accessibility frame.
    /// Whitespace inside a measured line still belongs to that line.
    func inWrappedGap(at point: CGPoint) -> Bool {
        wraps && !lines.isEmpty && !lines.contains { $0.box.contains(point) }
    }

    /// Word positions from the very same measurements as the sentence.
    /// A wrapped word can contribute more than one fragment.
    func rectangles(for word: NSRange) -> [CGRect] {
        lines.flatMap { line in
            line.fragments.compactMap { NSLocationInRange($0.start, word) ? $0.box : nil }
        }
    }

    func hit(at point: CGPoint) -> (offset: Int, frame: CGRect, line: CGRect)? {
        for line in lines where line.box.contains(point) {
            if let word = line.fragments.first(where: { $0.box.contains(point) }) {
                return (word.start, word.box, line.box)
            }
        }
        return nil
    }

    /// nil means the renderer did not supply measurements. An empty layout
    /// is authoritative too: the measured text may be entirely off screen.
    init?(in text: String, range: NSRange, viewport: CGRect, bounds: (NSRange) -> CGRect?) {
        guard range.length > 0, let valid = Range(range, in: text),
              let enclosing = bounds(range), enclosing.height > 4, enclosing.width > 0 else { return nil }
        guard enclosing.intersects(viewport) else { return }
        let words = text[valid].ranges(of: /\S+/)
        func inlineSpace(_ span: Range<String.Index>) -> Bool {
            !span.isEmpty && text[span].unicodeScalars.allSatisfy { $0.properties.generalCategory == .spaceSeparator }
        }
        guard let first = words.first, let last = words.last else {
            // A space between two styled words can be a run of its own.
            if inlineSpace(valid), let box = WordGeometry.visiblePart(of: enclosing, in: viewport) {
                lines.append(Line(box: box, fragments: []))
            }
            return
        }
        let glyph = first.lowerBound..<text.index(after: first.lowerBound)
        guard let height = bounds(NSRange(glyph, in: text))?.height, height > 4 else { return nil }
        // The viewport can leave just one row of a wrapped link visible.
        // Measure the full range before discarding offscreen fragments.
        wraps = enclosing.height > height + 1

        // Limit IPC on long code blocks and messages. Entire offscreen
        // groups can be rejected with one range query.
        func measure(_ slice: ArraySlice<Range<String.Index>>) {
            guard let start = slice.first?.lowerBound, let end = slice.last?.upperBound else { return }
            if slice.count > 32 {
                if let box = bounds(NSRange(start..<end, in: text)), !box.intersects(viewport) { return }
                let half = slice.count / 2
                measure(slice.prefix(half))
                measure(slice.dropFirst(half))
                return
            }
            for word in slice {
                let span = NSRange(word, in: text)
                guard let box = span == range ? enclosing : bounds(span), box.intersects(viewport) else { continue }
                append(word, in: text, start: span.location, box: box, height: height,
                       viewport: viewport, bounds: bounds)
            }
        }
        measure(words[...])

        // A space can belong to either side of an inline style change.
        // Measure it with the adjacent character to reject line wraps.
        // Extend only the sentence band, never a word's click target.
        guard !lines.isEmpty else { return }
        func includeSpace(_ space: Range<String.Index>, beside glyph: String.Index, on line: Int) {
            guard inlineSpace(space) else { return }
            let span = min(space.lowerBound, glyph)..<max(space.upperBound, text.index(after: glyph))
            guard let box = bounds(NSRange(span, in: text)), abs(box.height - height) <= 1,
                  box.intersects(lines[line].box) else { return }
            lines[line].box = lines[line].box.union(box.intersection(viewport))
        }
        includeSpace(valid.lowerBound..<first.lowerBound, beside: first.lowerBound, on: 0)
        includeSpace(last.upperBound..<valid.upperBound, beside: text.index(before: last.upperBound), on: lines.count - 1)
    }

    private mutating func append(_ span: Range<String.Index>, in text: String, start: Int,
                                 box: CGRect, height: CGFloat, viewport: CGRect,
                                 bounds: (NSRange) -> CGRect?) {
        guard box.height > 4, box.width > 0, box.intersects(viewport) else { return }
        // A URL or an unbroken word can wrap. Split at character boundaries
        // until every piece is on one row, preserving the original seek offset.
        if box.height > height + 1, text.index(after: span.lowerBound) != span.upperBound {
            let middle = text.index(span.lowerBound, offsetBy: text[span].count / 2)
            for part in [span.lowerBound..<middle, middle..<span.upperBound] {
                guard let sub = bounds(NSRange(part, in: text)) else { continue }
                append(part, in: text, start: start, box: sub, height: height, viewport: viewport, bounds: bounds)
            }
            return
        }
        guard let visible = WordGeometry.visiblePart(of: box, in: viewport) else { return }
        if let last = lines.indices.last, abs(lines[last].box.midY - visible.midY) <= 1 {
            lines[last].box = lines[last].box.union(visible)
            if let previous = lines[last].fragments.last, previous.start == start {
                lines[last].fragments.removeLast()
                lines[last].fragments.append(Fragment(start: start, box: previous.box.union(visible)))
            } else {
                lines[last].fragments.append(Fragment(start: start, box: visible))
            }
        } else {
            lines.append(Line(box: visible, fragments: [Fragment(start: start, box: visible)]))
        }
    }
}
