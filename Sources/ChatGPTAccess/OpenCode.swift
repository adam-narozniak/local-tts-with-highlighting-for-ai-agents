import Foundation

/// Rune exposes its view keys through AXIdentifier. Keys like "b0" repeat
/// in every answer, so they identify structure only, never a glyph source.
enum OpenCode {
    struct Row {
        let role: ChatRole
        let message: String
        let body: String

        init?(_ node: Node) {
            guard node.role == "AXGroup" else { return nil }
            let key = node.identifier
            if key.hasPrefix("u-"), key.count > 2 {
                role = .user
                message = String(key.dropFirst(2))
                body = "text-" + message
            } else if key.hasPrefix("t-"), let end = key.lastIndex(of: "-"),
                      key.distance(from: key.startIndex, to: end) > 2,
                      Int(key[key.index(after: end)...]) != nil {
                role = .assistant
                message = String(key[..<end].dropFirst(2))
                body = key + "-markdown"
            } else {
                return nil
            }
        }

        func findBody(in node: Node) -> Node? {
            guard !node.excluded, !node.isControl, !node.isLink else { return nil }
            if node.identifier == body { return node }
            guard node.role == "AXGroup", node.identifier != "prompt-footer" else { return nil }
            for child in node.children {
                if let found = findBody(in: child) { return found }
            }
            return nil
        }
    }

    /// The floating jump button overlays the middle of a line. Both sides
    /// remain visible, including the ends of words partially underneath it.
    static func visibleParts(of rect: CGRect, beside button: CGRect) -> [CGRect] {
        guard rect.intersects(button), button.minY <= rect.midY, rect.midY <= button.maxY else { return [rect] }
        let left = rect.divided(atDistance: max(0, button.minX - rect.minX), from: .minXEdge).slice
        let right = rect.divided(atDistance: max(0, rect.maxX - button.maxX), from: .maxXEdge).slice
        return [left, right].filter { $0.width >= 1 }
    }

    /// Each Rune static value is a whole Markdown block, including any
    /// inline styles. Tables identify the header row by key alone.
    static func normalize(_ node: inout Node) {
        if node.role == "AXStaticText" { node.startsParagraph = true }
        if node.subrole == "AXCodeStyleGroup" { node.classes.insert("code-block") }
        guard node.role == "AXTable" else { return }
        // A horizontal scroll view wraps the header and a second group
        // containing the data rows. Preserve the actual cell IDs.
        func rows(_ child: Node) -> [Node] {
            if child.role == "AXRow" { return [child] }
            guard child.role == "AXGroup" || child.role == "AXScrollArea" else { return [] }
            return child.children.flatMap(rows)
        }
        let flattened = node.children.flatMap(rows)
        if !flattened.isEmpty { node.children = flattened }
        if let first = flattened.first, first.identifier == "th" {
            node.columnHeaders.formUnion(first.children.map(\.id))
        }
    }

    /// Tool steps can separate the text parts of one assistant message.
    /// Keep a stable identity when the first part scrolls out of the tree.
    static func turns(in document: Node) -> [Transcript.Blocks] {
        guard document.subrole == "AXDocument", document.identifier == "timeline" else { return [] }
        var turns = [Transcript.Blocks]()
        for child in document.children {
            guard let row = Row(child) else { continue }
            let id = "\(document.id):\(row.role):\(row.message)"
            if turns.last?.id != id { turns.append(.init(id: id, role: row.role)) }
            guard let body = row.findBody(in: child) else { continue }
            turns[turns.count - 1].content.append(body)
        }
        return turns
    }

    /// Playback matches each original AX leaf once. Partition the resolved
    /// runs only after matching, including selections that begin mid-leaf.
    static func markingLinks(in passage: Passage, labels: [String: [NSRange]]) -> Passage {
        guard !labels.isEmpty else { return passage }
        var result = [Passage.Run]()
        for run in passage.runs {
            guard let links = labels[run.sourceID] else { result.append(run); continue }
            let local = NSRange(location: run.sourceStart, length: run.range.length)
            var start = local.location
            func append(until end: Int, link: Bool) {
                guard start < end else { return }
                let span = NSRange(location: run.messageOffset(for: start), length: end - start)
                result.append(.init(sourceID: run.sourceID, range: span, sourceStart: start,
                                    previousID: run.previousID, isCode: run.isCode, isLink: link,
                                    isTableCell: run.isTableCell, listMarkers: start == run.sourceStart ? run.listMarkers : []))
                start = end
            }
            for link in links {
                let overlap = NSIntersectionRange(link, local)
                guard overlap.length > 0 else { continue }
                append(until: overlap.location, link: false)
                append(until: NSMaxRange(overlap), link: true)
            }
            append(until: NSMaxRange(local), link: false)
        }
        return Passage(message: passage.message, runs: result)
    }

    /// A native link is a child of a single, full-paragraph AXValue. Keep
    /// offsets in that value and never append a separate accessible label.
    static func links(in text: String, labels: [(String, CGRect?)],
                      bounds: (NSRange) -> CGRect?) -> [NSRange] {
        var result = [NSRange]()
        let value = text as NSString
        for (caption, frame) in labels where !caption.isEmpty {
            var start = result.last.map(NSMaxRange) ?? 0
            var best: NSRange?
            var distance = CGFloat.infinity
            while start < value.length {
                let match = value.range(of: caption, options: .literal,
                                        range: NSRange(location: start, length: value.length - start))
                guard match.location != NSNotFound else { break }
                if best == nil { best = match }
                guard let frame, let box = bounds(match) else { break }
                let delta = abs(box.minX - frame.minX) + abs(box.minY - frame.minY)
                if delta < distance {
                    best = match
                    distance = delta
                }
                if delta < 1 { break }
                start = NSMaxRange(match)
            }
            if let best { result.append(best) }
        }
        return result
    }
}
