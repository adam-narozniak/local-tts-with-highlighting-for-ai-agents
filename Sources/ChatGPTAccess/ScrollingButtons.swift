import Foundation

/// During a vertical scroll the distance between two messages stays fixed.
/// Measure the column once, including rows just outside the viewport. One
/// unclipped glyph then moves every button, even if the top row disappears.
struct ScrollingButtons {
    private struct Column {
        let viewport: CGRect
        let left: CGFloat
        let reference: Int
        let message: ChatMessage
        let origin: CGRect
        let rows: [String: CGRect]
    }

    private var column: Column?

    /// The reader discards the column on every new conversation snapshot.
    /// The last idle measurement primes the first frame of the gesture.
    mutating func positions(in messages: [ChatMessage], layout: MessageAnchors,
                            glyph: (ChatMessage) -> CGRect?) -> [String: CGRect]? {
        let area = layout.viewport
        let travel = area.height / 2
        if let column, column.viewport == area, column.left == layout.leftEdge,
           messages.indices.contains(column.reference), messages[column.reference] == column.message,
           let live = glyph(column.message), live.minX == column.origin.minX,
           live.size == column.origin.size, abs(live.minY - column.origin.minY) <= travel {
            return layout.visibleRows(column.rows, offset: live.minY - column.origin.minY)
        }
        column = nil
        guard !messages.isEmpty else { return [:] }
        let buffer = area.insetBy(dx: 0, dy: -travel)
        let start = MessageAnchors.firstBelow(buffer.minY, in: messages, firstRun: glyph)
        // Missing ranges use the regular frame-based layout. Keep one
        // earlier row as a reference even in a very long single reply.
        guard start.lowerBound == start.upperBound else { return nil }
        let first = max(0, start.lowerBound - 1)
        var rows: [String: CGRect] = [:]
        var reference = first
        var distance = CGFloat.infinity
        for index in first..<messages.count {
            let message = messages[index]
            guard let box = glyph(message), box.height >= 10 else { return nil }
            rows[message.id] = box
            let offset = abs(box.midY - area.midY)
            if offset < distance {
                reference = index
                distance = offset
            }
            if box.minY > buffer.maxY { break }
        }
        // Reject a column measured across two renderer updates.
        let message = messages[reference]
        guard let origin = rows[message.id], glyph(messages[first]) == rows[messages[first].id] else { return nil }
        column = Column(viewport: area, left: layout.leftEdge, reference: reference,
                        message: message, origin: origin, rows: rows)
        return layout.visibleRows(rows, offset: 0)
    }
}
