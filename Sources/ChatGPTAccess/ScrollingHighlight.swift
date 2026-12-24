import Foundation

/// A vertical scroll translates the measured glyphs together. Read their
/// shape once per sentence, then ask ChatGPT for a single live position
/// each frame. All stored coordinates are unclipped Quartz points.
struct ScrollingHighlight {
    typealias Bounds = (_ sourceID: String, _ localRange: NSRange) -> CGRect?

    enum Result {
        case positioned(word: [CGRect], sentence: [CGRect])
        case movedDuringRead
        case unavailable
    }

    private struct Shape {
        let id: String
        let range: NSRange
        let viewport: CGRect
        let anchor: (id: String, range: NSRange)
        let origin: CGRect
        let runs: [RenderedText]
        let lines: [CGRect]

        // Keep full boxes. The shared layout moves and clips all overlays
        // only after the reader has accepted this sample.
        func position(_ word: NSRange, atY y: CGFloat) -> Result {
            let dy = y - origin.minY
            func move(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: 0, dy: dy) }
            return .positioned(word: runs.flatMap { $0.rectangles(for: word) }.map(move), sentence: lines.map(move))
        }
    }

    private var shape: Shape?

    mutating func resolve(_ spoken: SpokenRange, in passage: Passage, viewport: CGRect,
                          bounds: Bounds) -> Result {
        // Avoid measuring an entire pasted document as one unbroken sentence.
        // The regular path can skip offscreen groups in that case.
        guard let range = spoken.sentence, (1...2048).contains(range.length),
              Range(range, in: spoken.message.text) != nil, spoken.word.length > 0,
              NSIntersectionRange(range, spoken.word) == spoken.word,
              passage.contains(spoken.message) else { return .unavailable }

        if let shape, shape.id == spoken.message.id, shape.range == range, shape.viewport == viewport,
           let live = bounds(shape.anchor.id, shape.anchor.range),
           live.minX == shape.origin.minX, live.size == shape.origin.size {
            return shape.position(spoken.word, atY: live.minY)
        }

        shape = nil
        guard let first = passage.runs.first(where: { $0.localRange(for: range) != nil }),
              let local = first.localRange(for: range),
              let start = bounds(first.sourceID, local), start.height > 4, start.width > 0 else { return .unavailable }

        var measured = [RenderedText]()
        for run in passage.runs {
            let overlap = NSIntersectionRange(run.range, range)
            guard overlap.length > 0 else { continue }
            // Keep offsets in the original message, including selections
            // that start inside a styled run. Missing native bounds (e.g.
            // button links) use the ordinary mixed-layout path.
            var missing = false
            let rendered = RenderedText(in: spoken.message.text, range: overlap, viewport: .infinite) { span in
                guard let part = run.localRange(for: span), let box = bounds(run.sourceID, part) else {
                    missing = true
                    return nil
                }
                return box
            }
            guard let rendered, !missing else { return .unavailable }
            measured.append(rendered)
        }
        // AXFrame can stay pinned at a viewport edge during a scroll.
        // Compare the same unclipped native range on both sides of the read.
        guard let end = bounds(first.sourceID, local) else { return .unavailable }
        guard start == end else { return .movedDuringRead }
        let stable = Shape(id: spoken.message.id, range: range, viewport: viewport,
                           anchor: (first.sourceID, local), origin: start, runs: measured,
                           lines: WordGeometry.sentenceLines(measured.flatMap(\.rectangles)))
        shape = stable
        return stable.position(spoken.word, atY: end.minY)
    }
}
