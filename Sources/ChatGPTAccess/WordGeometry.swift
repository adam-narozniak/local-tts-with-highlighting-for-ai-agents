import AppKit
import CoreText

enum WordGeometry {
    // At default zoom a two-line body or code run is at least 30 points high.
    private static let wrappedHeight: CGFloat = 30

    /// Apply the same cutoff at the viewport edge while moving and at rest.
    static func visiblePart(of rect: CGRect, in viewport: CGRect) -> CGRect? {
        let box = rect.intersection(viewport)
        return box.height >= 7 && box.width > 0 ? box : nil
    }

    static func rectangles(in text: String, range: NSRange, frame: CGRect,
                           previous: CGRect?, native: CGRect?, code: Bool = false,
                           leadingIcon: Bool = false) -> [CGRect] {
        if let native, native.height > 4, native.width > 0, native.intersects(frame) {
            return [native.intersection(frame)]
        }
        return lines(in: text, frame: frame, previous: previous, code: code, leadingIcon: leadingIcon)
            .compactMap { $0.bounds(for: range) }
    }

    /// Adjacent runs can come from different styles in one list item.
    /// Draw a continuous sentence band across their seam, preserving the
    /// separate indents of wrapped lines and the space between table cells.
    static func sentenceLines(_ fragments: [CGRect]) -> [CGRect] {
        var lines: [CGRect] = []
        for fragment in fragments {
            if let last = lines.last, contiguous(last, fragment) {
                lines[lines.count - 1] = last.union(fragment)
            } else {
                lines.append(fragment)
            }
        }
        return lines
    }

    fileprivate static func contiguous(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.midY - b.midY) <= 2 && b.minX <= a.maxX + 2 && a.minX <= b.maxX + 2
    }

    /// Keep the clickable word fragment separate from the span across which
    /// the cursor can travel while the next word is being resolved.
    static func hit(at point: CGPoint, in text: String, range: NSRange,
                    frame: CGRect, previous: CGRect?, native: NSRange?, code: Bool = false,
                    nativeBounds: (NSRange) -> CGRect? = { _ in nil })
        -> (offset: Int, frame: CGRect?, line: CGRect?)? {
        guard frame.contains(point), let allowed = Range(range, in: text) else { return nil }
        let line = (native?.length ?? 0) > 0 ? nil :
            lines(in: text, frame: frame, previous: previous, code: code).first { $0.frame.contains(point) }
        for word in text[allowed].ranges(of: /\S+/) {
            let span = NSRange(word, in: text)
            if let native, native.length > 0 {
                guard NSIntersectionRange(native, span).length > 0 else { continue }
                // AXBoundsForRange can span several lines of a wrapped word.
                // Don't put a cursor target over unrelated text in that box.
                guard let box = nativeBounds(span), box.contains(point),
                      box.height > 4, box.height < wrappedHeight else { return (span.location, nil, nil) }
                // A native hit can come from a clipped run with unknown wrapping.
                let visible = box.intersection(frame)
                return (span.location, visible, visible)
            } else if let line, let box = line.bounds(for: span), box.contains(point) {
                return (span.location, box, line.readableBounds(in: text, allowed: range) ?? box)
            }
        }
        return nil
    }

    private struct Line {
        let text: CTLine
        let range: NSRange
        let frame: CGRect
        let scale: CGFloat

        /// A typesetter line can include indentation and the trailing space
        /// at a wrap. Only bridge spaces between words in this run.
        func readableBounds(in source: String, allowed: NSRange) -> CGRect? {
            guard let indices = Range(NSIntersectionRange(range, allowed), in: source) else { return nil }
            let fragment = source[indices]
            guard let first = fragment.firstIndex(where: { !$0.isWhitespace }),
                  let last = fragment.lastIndex(where: { !$0.isWhitespace }) else { return nil }
            return bounds(for: NSRange(first...last, in: source))
        }

        func bounds(for requested: NSRange) -> CGRect? {
            let overlap = NSIntersectionRange(range, requested)
            guard overlap.length > 0 else { return nil }
            let x1 = CTLineGetOffsetForStringIndex(text, overlap.location, nil)
            let x2 = CTLineGetOffsetForStringIndex(text, NSMaxRange(overlap), nil)
            let rect = CGRect(x: frame.minX + min(x1, x2) * scale, y: frame.minY,
                              width: abs(x2 - x1) * scale, height: frame.height).intersection(frame)
            return rect.isEmpty ? nil : rect
        }
    }

    /// Chromium may return a successful AXBoundsForRange with a zero-size
    /// rectangle. Estimate from the static text run only when its metrics and
    /// line count agree with the reported frame. Never project a clipped run.
    private static func lines(in text: String, frame: CGRect, previous: CGRect?, code: Bool,
                              leadingIcon: Bool = false) -> [Line] {
        let count = text.utf16.count
        guard count > 0, count < 10_000, frame.width >= 1, frame.height >= 10 else { return [] }
        // At default zoom, 14.1 pt SF matches the measured widths of wrapped
        // ChatGPT paragraphs. Code blocks use a smaller fixed-width grid.
        // AX rounds each edge to the nearest screen point.
        let height: CGFloat = code ? 15 : 17
        let baseline: CGFloat = code ? 20 : 23
        let single = frame.height < wrappedHeight
        let lineCount = single ? 1 : 1 + Int(((frame.height - height) / baseline).rounded())
        guard lineCount > 0, lineCount < 250 else { return [] }
        // The same 23 pt baseline produces both 40 and 41 pt two-line
        // boxes, depending on how Chromium rounds the outside edges.
        let measured = frame.height - baseline * CGFloat(lineCount - 1)
        let lineHeight = single ? frame.height : min(height + 1, max(height, measured))
        let advance = single ? 0 : (frame.height - lineHeight) / CGFloat(lineCount - 1)
        guard single || abs(advance - baseline) <= 2 else { return [] }
        // The observed 32-column code line spans 232 pt (7.23 pt per cell).
        let font = code ? NSFont.monospacedSystemFont(ofSize: 11.7, weight: .regular)
                        : NSFont.systemFont(ofSize: single ? 14.1 * lineHeight / 17 : 14.1,
                                            weight: leadingIcon ? .medium : .regular)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var offset = 0
        var lines: [Line] = []
        for lineIndex in 0..<lineCount {
            var inset: CGFloat = 0
            if !single, lineIndex == 0, let previous, abs(previous.minY - frame.minY) < 4 {
                inset = max(0, previous.maxX - frame.minX)
            }
            // File buttons expose only their full frame. The leading icon
            // and gap occupy 18 pt on a 17 pt row at default zoom.
            if leadingIcon && lineIndex == 0 { inset += 18 * lineHeight / 17 }
            let width = frame.width - inset
            guard width > 0, offset < count else { return [] }
            let length = single ? count : CTTypesetterSuggestLineBreak(typesetter, offset, width + 1)
            guard length > 0 else { return [] }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length))
            let naturalWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
            let scale = single ? width / max(1, naturalWidth) : 1
            guard (0.6...1.5).contains(scale) else { return [] }
            let bounds = CGRect(x: frame.minX + inset, y: frame.minY + CGFloat(lineIndex) * advance,
                                width: width, height: lineHeight)
            lines.append(Line(text: line, range: NSRange(location: offset, length: length), frame: bounds, scale: scale))
            offset += length
        }
        return offset == count ? lines : []
    }
}

extension Passage {
    /// Keep the hand steady when crossing an inline style. Only the hover
    /// span grows. Each click still needs its own measured word.
    func hoverLine(at index: Int, line: CGRect, measure: (Run) -> [CGRect]) -> CGRect {
        var result = line
        for step in [-1, 1] {
            var current = index
            while runs.indices.contains(current + step) {
                let next = current + step
                let neighbor = runs[next]
                guard !neighbor.isLink, neighbor.isCode == runs[index].isCode,
                      runs[max(current, next)].previousID == runs[min(current, next)].sourceID else { break }
                let rows = measure(neighbor)
                guard let edge = step < 0 ? rows.last : rows.first,
                      WordGeometry.contiguous(result, edge) else { break }
                result = result.union(edge)
                if rows.count > 1 { break }
                current = next
            }
        }
        return result
    }
}

extension Passage.Run {
    /// A selection or the last streaming snapshot may only cover part of a
    /// text node. Keep link labels readable but leave their clicks to ChatGPT.
    func wordHit(at point: CGPoint, in text: String, message: ChatMessage, frame: CGRect,
                 previous: CGRect?, native: NSRange?,
                 nativeBounds: (NSRange) -> CGRect? = { _ in nil })
        -> (offset: Int, frame: CGRect?, line: CGRect?)? {
        let limit = NSRange(location: 0, length: message.text.utf16.count)
        guard !isLink, let local = localRange(for: limit),
              let hit = WordGeometry.hit(at: point, in: text, range: local, frame: frame,
                                         previous: previous, native: native, code: isCode,
                                         nativeBounds: nativeBounds) else { return nil }
        return (messageOffset(for: hit.offset), hit.frame, hit.line)
    }
}
