import Foundation

/// Keep one moving reference across word and sentence changes. A long
/// message may have no visible start, so its sentence can also drive motion.
struct ScrollAlignment {
    private struct Reference: Equatable {
        let messageID: String
        let sentence: NSRange?
        let viewport: CGRect
        let x: CGFloat
        let size: CGSize
    }

    private var reference: Reference?
    private var motion = WheelMotion()
    private(set) var bounceOffsetY: CGFloat = 0

    mutating func present(_ raw: OverlayLayout, spoken: SpokenRange?, scroll: ScrollPhase) -> OverlayLayout {
        let dy: CGFloat
        if case .bounce(let offset) = scroll, let distance = raw.pointsToBottom,
           distance == 0 || bounceOffsetY < 0 {
            // Only start at the measured bottom. On reversal the document
            // moves under the remaining stretch for the first few frames.
            self = ScrollAlignment()
            bounceOffsetY = offset
            dy = offset
        } else {
            let lead = correction(for: raw, spoken: spoken, scroll: scroll)
            dy = max(lead, -(raw.pointsToBottom ?? .infinity))
        }
        func move(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: 0, dy: dy) }
        func visible(_ rect: CGRect) -> CGRect? {
            WordGeometry.visiblePart(of: move(rect), in: raw.viewport)
        }
        let words = raw.word.compactMap(visible)
        return OverlayLayout(viewport: raw.viewport,
                             anchors: dy == 0 ? raw.anchors : raw.anchors.mapValues(move),
                             word: words,
                             sentence: words.isEmpty ? [] : raw.sentence.compactMap(visible),
                             pointsToBottom: raw.pointsToBottom)
    }

    private mutating func correction(for raw: OverlayLayout, spoken: SpokenRange?, scroll: ScrollPhase) -> CGFloat {
        guard case .wheel = scroll else {
            self = ScrollAlignment()
            return 0
        }

        // Retain a row while it is visible. Crossing from one message to
        // another must never be interpreted as a very large scroll step.
        let id: String
        let range: NSRange?
        let rect: CGRect
        if let reference, reference.sentence == nil, let row = raw.anchors[reference.messageID] {
            (id, range, rect) = (reference.messageID, nil, row)
        } else if let row = raw.anchors.min(by: {
            abs($0.value.midY - raw.viewport.midY) < abs($1.value.midY - raw.viewport.midY)
        }) {
            (id, range, rect) = (row.key, nil, row.value)
        } else if let spoken, let sentence = spoken.sentence, let first = raw.sentence.first,
                  raw.word.contains(where: { $0.intersects(raw.viewport) }) {
            (id, range, rect) = (spoken.message.id, sentence, first)
        } else {
            self = ScrollAlignment()
            return 0
        }

        let next = Reference(messageID: id, sentence: range, viewport: raw.viewport, x: rect.minX, size: rect.size)
        if reference != next {
            self = ScrollAlignment()
            reference = next
        }
        return motion.position(rect.minY, scroll: scroll) - rect.minY
    }
}
