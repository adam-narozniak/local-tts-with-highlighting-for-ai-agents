import Foundation

/// A message's first text run fixes its vertical position. Both speakers share
/// the left edge of the transcript, even if a single right-aligned user bubble
/// or an indented list is all that currently fits in the viewport.
package struct MessageAnchors {
    /// Maximum distance from the shared column to the left of the Play panel.
    package static let buttonOffset: CGFloat = 40
    package static let buttonSize: CGFloat = 36

    /// The anchor's x is the shared conversation margin, even for a short
    /// right-aligned user bubble. Never put a hit target over the sidebar,
    /// composer or original text. Keep the same size for every visible row.
    package static func buttonFrame(for anchor: CGRect, in viewport: CGRect?, allowNarrow: Bool,
                                    avoiding control: CGRect = .null) -> CGRect? {
        let left = viewport?.minX ?? -.infinity
        let width = min(buttonSize, (anchor.minX - left - 1).rounded(.down))
        // A split pane can have only 16 points before the text.
        // Keep a tall click target in the gutter as the circle shrinks.
        guard width >= (allowNarrow ? 14 : 26) else { return nil }
        let height: CGFloat = width < 26 ? 30 : width
        let x = max(left, anchor.minX - MessageAnchors.buttonOffset)
        // Round ties in the same direction above and below the main
        // display. Chromium can report the same line as 17 or 18 pt high.
        let box = CGRect(x: x, y: floor(anchor.midY - height / 2 + 0.5), width: width, height: height)
        if let viewport, !viewport.contains(box) { return nil }
        return box.intersects(control) ? nil : box
    }

    let viewport: CGRect
    let column: CGRect?

    var leftEdge: CGFloat {
        if let column, column.width > 0, viewport.minX <= column.minX, column.minX < viewport.midX {
            return column.minX
        }
        // Older versions may omit the transcript wrapper. Use the centered
        // text width and narrow-pane margin at ChatGPT's default zoom.
        return viewport.minX + max(27, (viewport.width - 736) / 2)
    }

    /// Find the first turn below a Quartz y coordinate. When a node has
    /// disappeared the insertion point may be anywhere in the remaining range.
    static func firstBelow(_ y: CGFloat, in messages: [ChatMessage],
                           firstRun: (ChatMessage) -> CGRect?) -> ClosedRange<Int> {
        var low = 0, high = messages.count
        while low < high {
            let mid = low + (high - low) / 2
            guard let box = firstRun(messages[mid]) else { break }
            if box.minY <= y { low = mid + 1 }
            else { high = mid }
        }
        return low...high
    }

    /// The point may be in the turn immediately before the insertion point,
    /// even when the start of that turn has scrolled out of view.
    static func candidates(at y: CGFloat, in messages: [ChatMessage],
                           firstRun: (ChatMessage) -> CGRect?) -> ArraySlice<ChatMessage> {
        let start = firstBelow(y, in: messages, firstRun: firstRun)
        return messages[max(0, start.lowerBound - 1)..<start.upperBound]
    }

    /// The caller supplies messages in chat order. Each frame lookup crosses
    /// into ChatGPT, so find the visible slice before sampling individual rows.
    func visible(in messages: [ChatMessage], firstRun: (ChatMessage) -> CGRect?) -> [String: CGRect] {
        let low = Self.firstBelow(viewport.minY, in: messages, firstRun: firstRun).lowerBound
        var result: [String: CGRect] = [:]
        for message in messages[low...] {
            guard let box = firstRun(message) else { continue }
            if box.minY + 10 > viewport.maxY { break }
            result[message.id] = anchor(for: box)
        }
        return result
    }

    /// Only one turn can cross the top of a column. Never promote a
    /// clipped AXFrame to a sticky button, or put two buttons on one turn.
    func includingClippedTurn(_ rows: [String: CGRect], messages: [ChatMessage],
                              first: (ChatMessage) -> CGRect?, last: (ChatMessage) -> CGRect?) -> [String: CGRect] {
        let start = Self.firstBelow(viewport.minY, in: messages, firstRun: first)
        guard start.lowerBound == start.upperBound, start.lowerBound > 0 else { return rows }
        let message = messages[start.lowerBound - 1]
        guard rows[message.id] == nil, let end = last(message), let line = anchor(for: end),
              rows.values.allSatisfy({ abs($0.midY - line.midY) >= 36 }) else { return rows }
        var result = rows
        result[message.id] = line
        return result
    }

    func visibleRows(_ rows: [String: CGRect], offset: CGFloat) -> [String: CGRect] {
        rows.compactMapValues { anchor(for: $0.offsetBy(dx: 0, dy: offset)) }
    }

    /// A sticky prompt stays pinned near the top while its reply scrolls
    /// underneath. Drop any non-sticky anchor whose button would collide
    /// with the pinned prompt's button.
    func mergingSticky(_ rows: [String: CGRect], sticky: [String: CGRect]) -> [String: CGRect] {
        guard !sticky.isEmpty else { return rows }
        var result = rows.filter { _, row in
            sticky.values.allSatisfy { abs($0.midY - row.midY) >= 36 }
        }
        for (id, row) in sticky { result[id] = row }
        return result
    }

    func anchor(for box: CGRect) -> CGRect? {
        // Chromium pins fully clipped text to a 1 pt rectangle. A clipped
        // multi-line frame can be taller, but its original top is lost.
        guard box.height >= 10, box.minY > viewport.minY, box.intersects(viewport) else { return nil }
        let height = box.height < 30 ? box.height : 17
        guard box.minY + height <= viewport.maxY else { return nil }
        return CGRect(x: leftEdge, y: box.minY, width: box.width, height: height)
    }
}
