import Foundation

/// A mouse can deliver either discrete lines or a stream of pixel deltas.
/// The clock is the display's, in seconds, including across layout retries.
public enum ScrollPhase: Equatable, Sendable {
    case idle
    case direct
    /// The compositor can stretch past the bottom without scrolling the document.
    case bounce(offsetY: CGFloat)
    case wheel(timestamp: TimeInterval, interval: TimeInterval)
}

/// A single request for both parts of the marker, in message UTF-16 offsets.
public struct SpokenRange: Sendable {
    let message: ChatMessage
    let word: NSRange
    let sentence: NSRange?
    let follow: Bool

    public init(message: ChatMessage, word: NSRange, sentence: NSRange?, follow: Bool) {
        self.message = message
        self.word = word
        self.sentence = sentence
        self.follow = follow
    }
}

/// All rectangles in one sample share a viewport and Quartz coordinate space.
public struct OverlayLayout: Sendable {
    public let viewport: CGRect
    public let anchors: [String: CGRect]
    public let word: [CGRect]
    public let sentence: [CGRect]
    /// Distance from the transcript end to the composer, in points. Nil
    /// when the end is clipped or this chat doesn't expose both boundaries.
    public internal(set) var pointsToBottom: CGFloat?

    static func pointsToBottom(content: CGRect?, viewport: CGRect, scrollArea: CGRect) -> CGFloat? {
        guard let content, !content.isEmpty, content.intersects(viewport),
              viewport.maxY < scrollArea.maxY, content.maxY < scrollArea.maxY,
              content.maxY >= viewport.maxY - 1 else { return nil }
        // The two accessibility frames round their shared edge independently.
        let distance = content.maxY - viewport.maxY
        return distance <= 1 ? 0 : distance
    }
}

extension Passage {
    /// AXScrollToVisible centers an offscreen element. Stay within half a
    /// viewport of the word so the same scroll also reveals the word.
    func followTarget(at index: Int, word: CGRect?, viewport: CGRect, scrollArea: CGRect,
                      transcript: [Passage] = [],
                      bounds: (Run) -> CGRect?) -> Run {
        let original = runs[index]
        guard viewport.maxY < scrollArea.maxY, let word,
              word.maxY > viewport.maxY, word.minY < scrollArea.maxY else { return original }
        func canReveal(_ candidate: Run) -> Bool {
            guard let box = bounds(candidate), box.height > 4, box.width > 0 else { return false }
            // Even a partially clipped line can make Chromium scroll.
            // A tall table cell might center too far below the word.
            return box.minX < viewport.maxX && box.maxX > viewport.minX
                && box.maxY > scrollArea.maxY && box.midY >= word.minY
                && box.midY - word.minY <= viewport.height / 2
        }
        // AX queries are synchronous. Share one budget across both messages.
        let limit = 16
        let remaining = runs.dropFirst(index + 1)
        if let target = remaining.prefix(limit).first(where: canReveal) { return target }

        // The entire reply can fit behind the composer. Only use the very
        // next message's opening as a scroll target, never as spoken text.
        guard remaining.count < limit, message.role != .selection, let pane = message.origin?.pane,
              let current = transcript.firstIndex(where: { $0.contains(message) }),
              let next = transcript.dropFirst(current + 1).first,
              next.message.origin?.pane == pane,
              let opening = next.runs.first, canReveal(opening) else { return original }
        return opening
    }
}

/// Chromium shortens AXFrame at either edge of the scroll area. Re-wrapping
/// the entire text into that shorter rectangle shifts every visible line.
/// Restore the full height from a known complete measurement at the same width.
struct TextFrames {
    private struct Measurement {
        let text: String
        let frame: CGRect
        let previous: CGRect?
    }
    private var measured: [String: Measurement] = [:]

    mutating func retain(_ ids: Set<String>) {
        measured = measured.filter { ids.contains($0.key) }
    }

    struct Run {
        let frame: CGRect
        let previous: CGRect?
    }

    mutating func resolve(id: String, text: String, frame: CGRect, previous: CGRect? = nil,
                          scrollArea: CGRect) -> Run? {
        let top = frame.minY <= scrollArea.minY + 1
        let bottom = frame.maxY >= scrollArea.maxY - 1
        guard frame.height > 4, frame.intersects(scrollArea), !(top && bottom) else { return nil }
        if !top && !bottom {
            measured[id] = Measurement(text: text, frame: frame, previous: previous)
            return Run(frame: frame, previous: previous)
        }
        guard let known = measured[id], known.frame.width == frame.width,
              known.frame.height >= frame.height, known.text.utf16.elementsEqual(text.utf16) else { return nil }
        let y = top ? frame.maxY - known.frame.height : frame.minY
        // An inline prefix (for example a link) can be completely clipped.
        // Move its original position with the paragraph to preserve wrapping.
        let dx = frame.minX - known.frame.minX, dy = y - known.frame.minY
        return Run(frame: known.frame.offsetBy(dx: dx, dy: dy), previous: known.previous?.offsetBy(dx: dx, dy: dy))
    }
}
