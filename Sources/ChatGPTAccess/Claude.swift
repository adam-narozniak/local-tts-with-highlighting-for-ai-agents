import Foundation

/// Claude Desktop 20 uses a feed of articles in Chat and a virtual scroll
/// view in Code. Either can drop intermediate divs from the macOS AX tree.
enum Claude {
    static func isPane(_ node: Node) -> Bool {
        node.role == "AXGroup" && (node.classes.contains("dframe-pane")
            || node.classes.contains("epitaxy-chat-panel-body"))
    }

    static func isCodeViewport(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: [
            "h-full", "overflow-y-auto", "overflow-x-hidden", "[scrollbar-gutter:stable_both-edges]"
        ])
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
        return !node.classes.isDisjoint(with: [
            "hidden", "invisible", "katex", "katex-mathml", "cds-message-actions", "cds-toast-stack",
            "epitaxy-approval-card", "epitaxy-question-card", "epitaxy-tool-card-in-flow",
            "epitaxy-diff", "epitaxy-notice-row", "epitaxy-status-slot",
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
            if inWeb, isPane(node), index == nil || node.classes.contains("dframe-pane") {
                current = panes.count
                let primary = node.classes.contains("dframe-pane-primary")
                    || !node.classes.contains("dframe-pane") && panes.isEmpty
                panes.append(Pane(container: node.id, primary: primary, viewport: node.id))
            }
            if let current {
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

    /// Keep a row's identity as its streaming paragraphs are replaced.
    static func turns(in viewport: Node) -> [Transcript.Blocks] {
        let code = isCodeViewport(viewport)
        guard code || viewport.subrole == "AXApplicationGroup" else { return [] }
        var turns = [Transcript.Blocks]()
        var active: Int?
        func visit(_ node: Node, article: String?) {
            guard !excluded(node) else { return }
            if node.subrole == "AXDocumentArticle" {
                guard article == nil, code || node.classes.contains("group/message-row") else { return }
                active = nil
                for child in node.children { visit(child, article: node.id) }
                active = nil
                return
            }
            if isSpeaker(node), article != nil || code {
                active = nil
                if let role = speaker(node.text) {
                    active = turns.count
                    turns.append(.init(id: article ?? node.id, role: role))
                }
            } else if let role = body(node) {
                // A virtualized Code row can omit both its article and heading.
                // Each user wrapper starts a prompt, even after an interruption.
                let standalone = code && article == nil && node.classes.contains("epitaxy-user-turn")
                if let active, turns[active].role == role, !standalone || turns[active].content.isEmpty {
                    turns[active].content.append(node)
                } else if standalone || code && active == nil && article != nil {
                    active = turns.count
                    turns.append(.init(id: article ?? node.id, role: role, content: [node]))
                }
            } else if node.role == "AXGroup" {
                for child in node.children { visit(child, article: article) }
            }
        }
        visit(viewport, article: nil)
        return turns.filter { !$0.content.isEmpty }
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
