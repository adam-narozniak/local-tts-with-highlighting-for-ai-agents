import Foundation

/// Antigravity's scroll view contains sibling speaker headings and Markdown
/// blocks. Only the hidden turn headings in this stack can change speakers.
enum Antigravity {
    /// Side chats are auxiliary tabs. They have a system region and a
    /// padded scroll view instead of the main pane's Markdown table wrapper.
    enum Column {
        case primary, auxiliary

        init?(container: Node) {
            guard container.role == "AXGroup" else { return nil }
            if container.classes.contains("group/pane") { self = .primary }
            else if container.subrole == "AXLandmarkRegion" { self = .auxiliary }
            else { return nil }
        }

        init?(viewport: Node) {
            guard viewport.role == "AXGroup", viewport.classes.contains("overflow-y-auto") else { return nil }
            if viewport.classes.contains("md-table-bleed") { self = .primary }
            else if viewport.classes.isSuperset(of: ["overscroll-y-none", "px-4"]) {
                self = .auxiliary
            } else { return nil }
        }

        func pane(viewportID: String, hasComposer: Bool, hasPrimary: Bool) -> ChatPane? {
            // A file viewer can be an accessible region with scrollable text.
            // Require a local composer even before the first turn arrives.
            if self == .auxiliary && !hasComposer { return nil }
            return self == .primary && !hasPrimary ? .main : .side(viewportID)
        }
    }

    /// Chromium rounds adjoining AX frames independently. Give the shared
    /// pixel to the pane whose left gutter and button start at that edge.
    static func clip(_ viewport: CGRect, before neighbor: CGRect) -> CGRect {
        guard neighbor.minX > viewport.minX, viewport.intersects(neighbor) else { return viewport }
        return CGRect(x: viewport.minX, y: viewport.minY, width: neighbor.minX - viewport.minX,
                      height: viewport.height)
    }

    static func excluded(_ node: Node) -> Bool {
        // Embedded web apps, toolbars and the hidden MathML representation
        // have their own text trees, outside the message's selectable prose.
        node.role == "AXWebArea" || node.isEditor || node.excluded
            || ["AXApplicationGroup", "AXFieldset", "AXDocumentMath"].contains(node.subrole)
            || !node.classes.isDisjoint(with: ["group/embed", "surface-composer", "surface-composer-card"])
            || node.classes.contains("sr-only") && node.role != "AXHeading"
    }

    static func isStopButton(_ label: String) -> Bool {
        let action = label.lowercased().split(separator: "(", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ["stop", "stop generating", "stop response", "stop generation", "stop agent"].contains(action)
    }

    private static func speaker(_ node: Node) -> ChatRole? {
        guard node.role == "AXHeading", node.classes.contains("sr-only") else { return nil }
        switch node.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "you said", "you said:": return .user
        case "agent said", "agent said:": return .assistant
        default: return nil
        }
    }

    private static func stack(in node: Node) -> Node? {
        guard node.role == "AXGroup", !excluded(node) else { return nil }
        if node.children.contains(where: { speaker($0) != nil }) { return node }
        for child in node.children {
            if let stack = stack(in: child) { return stack }
        }
        return nil
    }

    /// The prompt is nested inside a bubble. Its timestamp and actions
    /// are siblings, as are the assistant's tool cards and feedback row.
    private static func bubble(in node: Node) -> Node? {
        guard node.role == "AXGroup", !excluded(node) else { return nil }
        if node.classes.contains("agy-user-bubble") { return node }
        for child in node.children {
            if let bubble = bubble(in: child) { return bubble }
        }
        return nil
    }

    static func transcript(in root: Node, streaming: Bool, pane: ChatPane = .main) -> Transcript {
        guard Column(viewport: root) != nil, let stack = stack(in: root) else {
            return Transcript(turns: [], streaming: false, pane: pane)
        }
        var turns = [Transcript.Blocks]()
        for child in stack.children {
            if let speaker = speaker(child) {
                turns.append(.init(id: child.id, role: speaker))
                continue
            }
            guard let index = turns.indices.last, !excluded(child), !child.classes.contains("sr-only") else { continue }
            if turns[index].role == .user {
                if let prompt = bubble(in: child) { turns[index].content.append(prompt) }
            } else if child.role == "AXHeading" || child.role == "AXList" || child.role == "AXTable"
                        || child.role == "AXGroup" && (child.classes.isEmpty || child.isCodeBlock
                        || child.classes.contains("md-table-host") || child.subrole == "AXCodeStyleGroup") {
                turns[index].content.append(child)
            }
        }
        return Transcript(turns: turns, streaming: streaming, pane: pane)
    }
}
