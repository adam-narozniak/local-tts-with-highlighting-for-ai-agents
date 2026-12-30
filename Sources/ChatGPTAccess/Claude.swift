import Foundation

/// Claude Desktop 20 uses a feed of articles in Chat and a virtual scroll
/// view in Code. Either can drop intermediate divs from the macOS AX tree.
enum Claude {
    static func isPane(_ node: Node) -> Bool {
        node.role == "AXGroup" && !node.classes.isDisjoint(with: [
            "dframe-pane", "epitaxy-chat-panel-body", "epitaxy-side-chat"
        ])
    }

    static func isCodeViewport(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: [
            "h-full", "overflow-x-hidden", "[scrollbar-gutter:stable_both-edges]"
        ]) && !node.classes.isDisjoint(with: ["overflow-y-auto", "[contain:strict]"])
    }

    // The Code input wrapper owns focus even when its editor is empty.
    // Retain the handle, but never descend into a draft.
    static func isInput(_ node: Node) -> Bool {
        node.isEditor || node.classes.contains("epitaxy-prompt-input")
    }

    static func excluded(_ node: Node) -> Bool {
        if isInput(node) || node.excluded || node.role == "AXWebArea"
            || node.isControl && !node.isLink { return true }
        if ["AXApplicationDialog", "AXAlertDialog", "AXTimeGroup", "AXDocumentMath",
            "AXFieldset"].contains(node.subrole) { return true }
        // Claude reuses the diff renderer for Markdown fences. The terminal
        // output is a sibling of the source and must never supply speech.
        if node.classes.contains("epitaxy-diff") && !node.classes.contains("epitaxy-fence") { return true }
        if node.classes.isSuperset(of: ["epitaxy-card-outline-overlay", "text-code"]) { return true }
        return !node.classes.isDisjoint(with: [
            "hidden", "invisible", "katex", "katex-mathml", "cds-message-actions", "cds-toast-stack",
            "epitaxy-approval-card", "epitaxy-question-card", "epitaxy-tool-card-in-flow",
            "epitaxy-notice-row", "epitaxy-status-slot",
            "epitaxy-message-reactions", "epitaxy-user-attachments", "epitaxy-document-prose",
            "cds-message-actions-outset", "sticky"
        ]) || node.classes.contains("sr-only") && node.role != "AXHeading"
    }

    static func isSpeaker(_ node: Node) -> Bool {
        node.role == "AXHeading" && node.classes.contains("sr-only")
    }

    /// The rest of the accessible heading may quote the message. Keep only
    /// the role, and always take speech and word positions from visible leaves.
    static func speaker(_ label: String) -> ChatRole? {
        if label == "You said" || label.hasPrefix("You said:") { return .user }
        if label == "Claude responded" || label.hasPrefix("Claude responded:") { return .assistant }
        return nil
    }

    static func body(_ node: Node) -> ChatRole? {
        if node.role == "AXList", node.classes.contains("epitaxy-user-list") { return .user }
        guard node.role == "AXGroup" else { return nil }
        if node.classes.contains("cds-message-bubble") || node.classes.contains("epitaxy-user-turn")
            || node.classes.isSuperset(of: ["text-prose", "whitespace-pre-wrap"]) {
            return .user
        }
        if node.classes.contains("prose") || node.classes.contains("standard-markdown") { return .assistant }
        return nil
    }

    static func isStopButton(_ label: String) -> Bool {
        let action = label.split(separator: "(", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
        return ["Stop", "Stop response", "Stop generating"].contains(action)
    }

    struct Pane {
        let container: String
        let primary: Bool
        var viewport: String
        var header: String?
        var footer: String?
        var editors = [String]()
        var streaming = false
        var turns = [Transcript.Blocks]()
    }

    static func panes(in window: Node) -> [Pane] {
        var panes = [Pane]()
        func visit(_ node: Node, inWeb: Bool, index: Int?) {
            if node.role == "AXWebArea" {
                guard !inWeb else { return }
                for child in node.children { visit(child, inWeb: true, index: nil) }
                return
            }
            if let index {
                if isInput(node) { panes[index].editors.append(node.id); return }
                if node.role == "AXButton" {
                    if isStopButton(node.text) { panes[index].streaming = true }
                    return
                }
            }
            guard !excluded(node), !node.isLink else { return }
            var current = index
            // A Code side session lives inside its owning desktop frame.
            // Its application group is a focus boundary, not the feed itself.
            let side = node.classes.contains("epitaxy-side-chat")
            if inWeb, isPane(node), index == nil || side || node.classes.contains("dframe-pane") {
                current = panes.count
                let primary = node.classes.contains("dframe-pane-primary")
                    || !side && !node.classes.contains("dframe-pane") && panes.isEmpty
                panes.append(Pane(container: node.id, primary: primary, viewport: node.id))
            } else if let current {
                if node.classes.contains("dframe-header") || node.classes.contains("shell-title-row") {
                    panes[current].header = node.id
                    return
                }
                if node.subrole == "AXSectionFooter" { panes[current].footer = node.id }
                if isCodeViewport(node) || node.subrole == "AXApplicationGroup" {
                    let messages = turns(in: node)
                    if !messages.isEmpty {
                        panes[current].viewport = node.id
                        panes[current].turns = messages
                        return
                    }
                }
            }
            for child in node.children { visit(child, inWeb: inWeb, index: current) }
        }
        visit(window, inWeb: false, index: nil)
        // Keep an empty composer as a focus target alongside a populated
        // neighbor. A command in the empty chat must never read the neighbor.
        guard panes.contains(where: { !$0.turns.isEmpty }) else { return [] }
        return panes.filter { !$0.turns.isEmpty || !$0.editors.isEmpty }
    }

    /// Chat wraps each turn in an article. Code assigns the article only to
    /// the first virtual row, which can be a tool with no readable words.
    /// Keep its ID for subsequent message rows until the next turn begins.
    static func turns(in viewport: Node) -> [Transcript.Blocks] {
        let code = isCodeViewport(viewport)
        guard code || viewport.subrole == "AXApplicationGroup" else { return [] }
        var turns = [Transcript.Blocks]()
        var pending: String?
        var current: Transcript.Blocks?

        func finish() {
            if let current, !current.content.isEmpty { turns.append(current) }
            current = nil
            pending = nil
        }

        func visit(_ node: Node, article: String?, rowID: String?) {
            guard !excluded(node), !isPane(node) else { return }
            if node.subrole == "AXDocumentArticle" {
                guard article == nil, code || node.classes.contains("group/message-row") else { return }
                finish()
                pending = node.id
                for child in node.children { visit(child, article: node.id, rowID: nil) }
                if !code { finish() }
                return
            }
            if isSpeaker(node), article != nil || code {
                finish()
                if let role = speaker(node.text) {
                    current = .init(id: article ?? node.id, role: role)
                }
                return
            }
            if let role = body(node) {
                if code, article == nil, node.classes.contains("epitaxy-user-turn") {
                    // A standalone prompt can interrupt a reply or follow a
                    // previous prompt without an accessible speaker heading.
                    if current?.role != .user || current?.content.isEmpty != true { finish() }
                    if current == nil { current = .init(id: node.id, role: .user) }
                }
                if code, current == nil, let article {
                    current = .init(id: article, role: role)
                } else if code, article == nil, role == .assistant, let rowID {
                    // When virtualization unloads the opening article, the
                    // first mounted message row anchors the remaining reply.
                    if current?.role == .user { finish() }
                    if current == nil { current = .init(id: pending ?? rowID, role: .assistant) }
                }
                if current?.role == role { current?.content.append(node) }
                return
            }
            guard node.role == "AXGroup" else { return }
            let isRow = !node.classes.isDisjoint(with: ["flow-root", "group/message-row"])
            let row = rowID ?? (isRow ? node.id : nil)
            for child in node.children { visit(child, article: article, rowID: row) }
        }
        visit(viewport, article: nil, rowID: nil)
        finish()
        return turns
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        let blocks = turns.map { turn in
            var result = turn
            if turn.role == .assistant {
                result.content = turn.content.flatMap { body in
                    body.children.flatMap { block in
                        block.classes.contains("standard-markdown") ? block.children : [block]
                    }
                }
            }
            return result
        }
        return Transcript(turns: blocks, streaming: streaming, pane: pane, excluding: excluded)
    }
}
