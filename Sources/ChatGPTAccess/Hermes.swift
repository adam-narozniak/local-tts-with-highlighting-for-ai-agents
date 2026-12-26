import AppKit
import Foundation

/// Hermes Agent renders 1-on-1 threads inside a chat surface containing an
/// `aui_thread-viewport` scroll container, an `aui_thread-content` column and
/// a docked or popped-out composer. Multi-agent group chats use an accessible
/// log transcript (`AXApplicationLog`) inside a room surface.
enum Hermes {
    enum Kind: Equatable {
        case chat, room
    }

    static func isChatSurface(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["bg-(--ui-chat-surface-background)", "isolate", "flex-col"])
    }

    static func isRoomSurface(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["flex", "h-full", "min-h-0"])
            && !node.classes.contains("flex-col")
    }

    static func viewportKind(_ node: Node) -> Kind? {
        guard node.role == "AXGroup",
              node.classes.isSuperset(of: ["overflow-y-auto", "overscroll-contain"]) else { return nil }
        if node.classes.isSuperset(of: ["size-full", "overflow-x-hidden"]) {
            return .chat
        }
        if node.subrole == "AXApplicationLog", node.classes.contains("px-4") {
            return .room
        }
        return nil
    }

    static func isThreadContent(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["max-w-(--composer-width)", "min-h-full", "flex-col"])
    }

    static func isRoomColumn(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["max-w-[var(--portal-conversation-column,48rem)]", "min-h-full", "flex-col"])
    }

    static func isMessageGroup(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["pb-(--conversation-turn-gap)", "[contain-intrinsic-size:auto_37.5rem]"])
    }

    static func isTurnPair(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.contains("composer-human-ai-pair-container")
    }

    static func isAssistantMarkdown(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.contains("aui-md")
            && !node.classes.contains("text-muted-foreground/85")
            && !excluded(node)
    }

    static func isComposerDock(_ node: Node) -> Bool {
        (node.role == "AXGroup" || node.role == "AXForm")
            && (node.classes.contains("group/composer-dock") || node.classes.contains("group/composer"))
    }

    static func isDockedComposer(_ node: Node) -> Bool {
        node.classes.contains("absolute") && !node.classes.contains("fixed")
    }

    static func isComposerRoot(_ node: Node) -> Bool {
        (node.role == "AXGroup" || node.role == "AXForm") && node.classes.contains("group/composer")
    }

    static func isUserTurn(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.contains("group/user-message")
    }

    static func isStickyUserTurn(_ node: Node) -> Bool {
        isUserTurn(node) && node.classes.contains("sticky")
    }

    static func isUserBubble(_ node: Node) -> Bool {
        (node.role == "AXButton" || node.role == "AXGroup")
            && node.classes.contains("composer-human-message")
            && !node.classes.contains("ui-prompt-input__container")
    }

    static func isAssistantContent(_ node: Node) -> Bool {
        node.role == "AXGroup"
            && node.classes.isSuperset(of: ["wrap-anywhere", "text-pretty", "leading-(--dt-line-height)"])
            && !node.classes.contains("composer-human-message")
    }

    static func isRoomMessage(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.contains("group/room-message")
    }

    static func isStopButton(_ node: Node, label: String) -> Bool {
        guard node.role == "AXButton" else { return false }
        if node.classes.contains("portal-composer-stop") { return true }
        return isStopButton(label)
    }

    static func isStopButton(_ label: String) -> Bool {
        let action = label.lowercased().split(separator: "(", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ["stop", "stop generating", "stop response", "stop generation", "stop agent"].contains(action)
    }

    static func excluded(_ node: Node) -> Bool {
        // Thinking disclosures, tool groups, error cards, action bars, timestamps,
        // branch pickers, MathML and embedded web views stay outside message speech.
        // Keep `group/code` cards intact so the user's code policy controls them.
        if node.role == "AXWebArea" || node.isEditor || node.excluded { return true }
        if ["AXApplicationGroup", "AXFieldset", "AXDocumentMath", "AXAlertDialog", "AXTimeGroup"].contains(node.subrole) {
            return true
        }
        if !node.classes.isDisjoint(with: [
            "hidden", "invisible", "sr-only", "katex-mathml",
            "gap-(--tool-row-gap)", "group/tool-block", "group/disclosure-row",
            "aui-error-card", "aui-message-actions-desktop", "aui-message-actions-touch",
            "in-data-response-hover:opacity-100",
            "checkpoint-container", "pr-(--message-text-indent)",
            "text-(--conversation-scaffold-meta)", "ui-prompt-input__container"
        ]) { return true }
        // Reasoning scratchpads use `aui-md` with muted secondary ink; ordinary
        // blockquotes also use that ink class without `aui-md`, so keep them.
        if node.classes.contains("aui-md") && node.classes.contains("text-muted-foreground/85") {
            return true
        }
        if node.classes.contains("text-[length:var(--conversation-tool-font-size)]"),
           !node.classes.contains("group/code") {
            return true
        }
        if node.classes.isSuperset(of: ["pointer-events-none", "right-2", "bottom-2"]) {
            return true
        }
        return false
    }

    /// Clip a pane against an adjoining right or lower neighbor when Chromium
    /// rounds their shared border into both accessibility frames.
    static func clip(_ viewport: CGRect, before neighbor: CGRect) -> CGRect {
        let overlap = viewport.intersection(neighbor)
        guard !overlap.isNull, !overlap.isEmpty else { return viewport }
        if overlap.width <= overlap.height, neighbor.minX > viewport.minX {
            return CGRect(x: viewport.minX, y: viewport.minY, width: neighbor.minX - viewport.minX,
                          height: viewport.height)
        }
        if overlap.height < overlap.width, neighbor.minY > viewport.minY {
            return CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width,
                          height: neighbor.minY - viewport.minY)
        }
        return viewport
    }

    /// In Portal and frameless windows, Hermes renders an aria-hidden titlebar
    /// scrim over the top of `aui_thread-viewport`. Reserve the standard 46 pt
    /// header band when the viewport reaches the top of the window so highlights
    /// stay below the titlebar and the player bar remains inside the window.
    static func clipTitlebar(_ viewport: CGRect, in window: CGRect) -> CGRect {
        let topClearance = viewport.minY - window.minY
        guard topClearance >= 0, topClearance < 34 else { return viewport }
        let inset = min(46 - topClearance, viewport.height / 2)
        guard inset > 0 else { return viewport }
        return viewport.divided(atDistance: inset, from: .minYEdge).remainder
    }

    /// Trim a word or sentence highlight so it never draws on top of the
    /// floating sticky user prompt pinned over the same line.
    static func clip(_ rect: CGRect, outside sticky: CGRect) -> CGRect? {
        guard rect.intersects(sticky),
              sticky.minY <= rect.midY, rect.midY <= sticky.maxY else { return rect }
        let left = sticky.minX - rect.minX
        let right = rect.maxX - sticky.maxX
        if left >= 4 && left >= right {
            return CGRect(x: rect.minX, y: rect.minY, width: left, height: rect.height)
        }
        if right >= 4 {
            return CGRect(x: sticky.maxX, y: rect.minY, width: right, height: rect.height)
        }
        return nil
    }

    /// Leaf user-bubble buttons report their outer pill frame (border + padding)
    /// without text children. Strip the pill chrome before projecting words.
    static func bubbleInsets(for node: Node) -> NSEdgeInsets {
        guard node.isUserBubbleControl else { return NSEdgeInsets() }
        let border: CGFloat = node.classes.contains("border") ? 1 : 0
        let left: CGFloat = (node.classes.contains("px-3") ? 12 : 0) + border
        let right: CGFloat = (node.classes.contains("pr-9") ? 36 : (node.classes.contains("px-3") ? 12 : 0)) + border
        let vertical: CGFloat = (node.classes.contains("py-2") ? 8 : 0) + border
        return NSEdgeInsets(top: vertical, left: left, bottom: vertical, right: right)
    }

    static func inset(_ frame: CGRect, by insets: NSEdgeInsets) -> CGRect {
        let width = frame.width - insets.left - insets.right
        let height = frame.height - insets.top - insets.bottom
        guard width >= 4, height >= 10 else { return frame }
        return CGRect(x: frame.minX + insets.left, y: frame.minY + insets.top, width: width, height: height)
    }

    static func transcript(in root: Node, streaming: Bool, pane: ChatPane = .main)
        -> (transcript: Transcript, stickyIDs: Set<String>) {
        guard let kind = viewportKind(root) else {
            return (Transcript(turns: [], streaming: false, pane: pane), [])
        }
        switch kind {
        case .chat:
            guard let content = find(in: root, matching: isThreadContent) else {
                return (Transcript(turns: [], streaming: false, pane: pane), [])
            }
            var turns = [Transcript.Blocks]()
            var stickyIDs = Set<String>()
            collectChatTurns(in: content, turns: &turns, stickyIDs: &stickyIDs)
            return (Transcript(turns: turns, streaming: streaming, pane: pane, excluding: excluded), stickyIDs)
        case .room:
            guard let column = find(in: root, matching: isRoomColumn) else {
                return (Transcript(turns: [], streaming: false, pane: pane), [])
            }
            var turns = [Transcript.Blocks]()
            collectRoomTurns(in: column, turns: &turns)
            return (Transcript(turns: turns, streaming: streaming, pane: pane, excluding: excluded), [])
        }
    }

    private static func find(in node: Node, matching predicate: (Node) -> Bool) -> Node? {
        guard !excluded(node) else { return nil }
        if predicate(node) { return node }
        for child in node.children {
            if let found = find(in: child, matching: predicate) { return found }
        }
        return nil
    }

    private static func collectChatTurns(in node: Node, turns: inout [Transcript.Blocks],
                                         stickyIDs: inout Set<String>) {
        guard !excluded(node) else { return }
        if isUserTurn(node) {
            if let bubble = find(in: node, matching: isUserBubble) {
                turns.append(.init(id: bubble.id, role: .user, content: userBlocks(in: bubble)))
                if isStickyUserTurn(node) { stickyIDs.insert(bubble.id) }
            }
            return
        }
        if isUserBubble(node) {
            turns.append(.init(id: node.id, role: .user, content: userBlocks(in: node)))
            return
        }
        if isAssistantMarkdown(node) {
            turns.append(.init(id: node.id, role: .assistant, content: markdownBlocks(in: node)))
            return
        }
        guard node.role == "AXGroup" else { return }
        for child in node.children {
            collectChatTurns(in: child, turns: &turns, stickyIDs: &stickyIDs)
        }
    }

    private static func collectRoomTurns(in node: Node, turns: inout [Transcript.Blocks]) {
        guard !excluded(node) else { return }
        if isRoomMessage(node) {
            if node.classes.contains("items-end"), let bubble = find(in: node, matching: isUserBubble) {
                turns.append(.init(id: bubble.id, role: .user, content: userBlocks(in: bubble)))
            } else if node.classes.contains("items-start") {
                var assistantTurns = [Transcript.Blocks]()
                collectRoomAssistant(in: node, turns: &assistantTurns)
                if !assistantTurns.isEmpty {
                    turns.append(contentsOf: assistantTurns)
                } else if let body = find(in: node, matching: isAssistantContent) {
                    turns.append(.init(id: body.id, role: .assistant, content: [body]))
                }
            }
            return
        }
        if isUserBubble(node) {
            turns.append(.init(id: node.id, role: .user, content: userBlocks(in: node)))
            return
        }
        if isAssistantMarkdown(node) {
            turns.append(.init(id: node.id, role: .assistant, content: markdownBlocks(in: node)))
            return
        }
        if isAssistantContent(node) {
            var assistantTurns = [Transcript.Blocks]()
            collectRoomAssistant(in: node, turns: &assistantTurns)
            if !assistantTurns.isEmpty {
                turns.append(contentsOf: assistantTurns)
            } else {
                turns.append(.init(id: node.id, role: .assistant, content: [node]))
            }
            return
        }
        guard node.role == "AXGroup" else { return }
        for child in node.children {
            collectRoomTurns(in: child, turns: &turns)
        }
    }

    private static func collectRoomAssistant(in node: Node, turns: inout [Transcript.Blocks]) {
        guard !excluded(node) else { return }
        if isAssistantMarkdown(node) {
            turns.append(.init(id: node.id, role: .assistant, content: markdownBlocks(in: node)))
            return
        }
        guard node.role == "AXGroup" else { return }
        for child in node.children {
            collectRoomAssistant(in: child, turns: &turns)
        }
    }

    private static func userBlocks(in bubble: Node) -> [Node] {
        // Keep a leaf button whole when Chromium omits children and supplies
        // its visible text through text markers.
        guard !bubble.children.isEmpty else { return [bubble] }
        return [bubble]
    }

    private static func markdownBlocks(in node: Node) -> [Node] {
        // Streamdown wraps parsed markdown blocks in a `space-y-4` container
        // and the plain >200 KB fallback wraps chunks in a `p-2` container.
        if node.children.count == 1, let inner = node.children.first,
           inner.role == "AXGroup", !inner.isCodeBlock,
           inner.classes.contains("space-y-4") || inner.classes.contains("p-2") {
            return inner.children
        }
        return node.children
    }
}
