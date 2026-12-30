import Foundation

/// Kiro's built-in agent and third-party extensions all run in webviews.
/// Admit the agent's frames only, then scope all discovery to one timeline.
enum Kiro: WebChatParser {
    static func isAgentFrame(_ url: URL?) -> Bool {
        guard let url, url.scheme == "vscode-webview", url.path == "/index.html",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return query.filter { $0.name == "extensionId" }.map(\.value) == ["kiro.kiroAgent"]
    }

    static let activeActions: Set<String> = ["Cancel", "Steer the running agent (Enter)", "Interrupt and send (Enter)"]
    static func tracksButton(_ node: Node) -> Bool { node.classes.contains("kiro-copy-message-trigger") }

    private static func user(_ node: Node) -> Bool { node.classes.contains("user-message-text") }
    private static func agent(_ node: Node) -> Bool { node.classes.contains("agent-message-markdown") }
    private static func label(_ node: Node) -> Bool { node.classes.contains("agent-message-role") }
    private static func composer(_ node: Node) -> Bool { node.classes.contains("session-view-input") }

    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement {
        if node.isEditor { return node.classes.contains("chat-input-content") ? .editor : .ignore }
        if composer(node) { return .composer }
        if tracksButton(node) || user(node) || agent(node) || label(node) ||
            node.classes.contains("kiro-last-prompt-jump") { return .body }
        if excluded(node) { return .ignore }
        return .container
    }

    static func excluded(_ node: Node) -> Bool {
        node.isEditor || node.isControl && !node.isLink
            || ["AXApplicationDialog", "AXAlertDialog", "AXApplicationStatus", "AXDocumentMath"].contains(node.subrole)
            || !node.classes.isDisjoint(with: [
                "kiro-sign-in-overlay-visible", "monaco-editor", "xterm", "hidden", "sr-only", "katex",
                "kiro-icon", "codicon", "kiro-session-messages", "kiro-session-message",
                "kiro-document-strip", "image-strip",
                "agent-thought-content", "tool-call-group-content", "kiro-turn-usage-summary",
                "kiro-more-options", "kiro-steering-response", "kiro-user-input-card", "collapsible-content"
            ])
    }

    static func panes(in window: Node) -> [WebChatPane] { panes(in: window) { _ in nil } }

    static func panes(in window: Node, frame: (String) -> CGRect?) -> [WebChatPane] {
        var result = [WebChatPane]()
        func visit(_ node: Node, webview: Bool) {
            guard !excluded(node) else { return }
            if webview, node.classes.contains("session-view-container") {
                if let timeline = node.children.first(where: { $0.classes.contains("session-view-timeline") }) {
                    result.append(pane(in: node, timeline: timeline, frame: frame))
                }
                return
            }
            let inside = webview || node.classes.contains("webview-overlay-content")
            for child in node.children { visit(child, webview: inside) }
        }
        visit(window, webview: false)
        return result
    }

    /// The checkpoint extends to both padded edges. In sessions without
    /// checkpoints, the speaker starts 50 CSS pixels into an 8px-padded
    /// timeline. Both distances scale with the editor's zoom.
    private struct Column {
        let area: CGRect
        let inset: CGFloat
        let edge: CGFloat?

        init?(_ list: Node, viewport: CGRect?, frame: (String) -> CGRect?) {
            guard let viewport else { return nil }
            area = viewport
            if let bar = list.children.first(where: { $0.classes.contains("kiro-checkpoint-bar") }),
               let box = frame(bar.id), box.width > viewport.width / 2 {
                inset = box.minX - viewport.minX
                edge = box.maxX - inset
            } else {
                let role = list.children.first(where: label).flatMap { frame($0.id) }
                inset = role.map { ($0.minX - viewport.minX) * 8 / 50 } ?? 8
                edge = nil
            }
        }

        func role(of box: CGRect) -> ChatRole? {
            guard box.width > 1, inset > 0 else { return nil }
            if abs(box.minX - area.minX - inset) <= 2 { return .assistant }
            // Native scrollbars can reduce the usable width by a further
            // 11–15 points without changing the enclosing AX viewport.
            let right = area.maxX - 2 * inset
            let aligned = edge.map { abs(box.maxX - $0) <= 2 } ?? ((right - 17)...(right + 2)).contains(box.maxX)
            return aligned && box.minX > area.minX + 2 * inset ? .user : nil
        }
    }

    private static func pane(in root: Node, timeline: Node, frame: (String) -> CGRect?) -> WebChatPane {
        let list = timeline.children.first { $0.classes.contains("session-view-content") } ?? timeline
        var pane = WebChatPane(viewport: timeline.id, container: root.id, column: timeline.id)
        pane.jumpOverlay = timeline.children.first { $0.classes.contains("kiro-last-prompt-jump") }?.id
        func inspect(_ node: Node) {
            if node.isEditor { pane.editors.append(node.id); return }
            if node.role == "AXButton", activeActions.contains(node.text) { pane.streaming = true }
            for child in node.children { inspect(child) }
        }
        for child in root.children where composer(child) { inspect(child) }

        // Chromium often flattens every message div. The checkpoint, speaker
        // and Copy controls survive. Only direct Markdown blocks on the
        // appropriate side of the list belong to a flattened message.
        let column = Column(list, viewport: frame(timeline.id), frame: frame)
        var speaker: String?
        var checkpoint: String?
        var current: Transcript.Blocks?
        func finish() {
            if let current, !current.content.isEmpty { pane.turns.append(current) }
            current = nil
        }
        func append(_ body: Node, role: ChatRole, id: String) {
            if current?.role != role {
                finish()
                current = Transcript.Blocks(id: id, role: role)
            }
            current?.content.append(body)
        }
        for child in list.children {
            if child.classes.contains("kiro-checkpoint-bar") || tracksButton(child) {
                finish()
                checkpoint = tracksButton(child) ? nil : child.id
                speaker = nil
            } else if label(child) {
                speaker = child.id
                checkpoint = nil
                pane.speakerLabels[child.id] = child.id
            } else if child.classes.contains("user-message") {
                finish()
                speaker = nil
                for bubble in child.children where bubble.classes.contains("user-message-body") {
                    for body in bubble.children where user(body) { append(body, role: .user, id: child.id) }
                }
            } else if child.classes.contains("agent-message") {
                if let meta = child.children.first(where: { $0.classes.contains("agent-message-meta") }),
                   let title = meta.children.first(where: label) { pane.speakerLabels[child.id] = title.id }
                for body in child.children where agent(body) { append(body, role: .assistant, id: child.id) }
            } else if isBlock(child), let box = frame(child.id), let role = column?.role(of: box) {
                if role == .user {
                    speaker = nil
                    append(child, role: .user, id: checkpoint ?? child.id)
                } else if let speaker {
                    append(child, role: .assistant, id: speaker)
                }
            }
        }
        finish()
        return pane
    }

    private static func isBlock(_ node: Node) -> Bool {
        guard !excluded(node) else { return false }
        if node.role == "AXGroup" {
            return node.classes.isEmpty && node.subrole.isEmpty || isFence(node) || quote(node)
        }
        return ["AXHeading", "AXList", "AXTable"].contains(node.role)
    }

    private static func quote(_ node: Node) -> Bool {
        node.subrole == "AXBlockQuote" || node.classes.isSuperset(of: ["border-l-4", "pl-4", "italic"])
    }

    static func isFence(_ node: Node) -> Bool {
        node.classes.isSuperset(of: ["bg-sidebar", "rounded-xl", "flex-col"])
    }

    static func code(_ node: Node) -> Bool {
        node.subrole == "AXCodeStyleGroup" && node.classes.contains("[counter-reset:line]")
    }

    static func clips(_ node: Node) -> Bool {
        node.role == "AXTable" || node.classes.contains("overflow-x-auto") || isFence(node)
    }

    private static func normalize(_ node: Node) -> Node {
        var result = node
        if code(node) || node.subrole == "AXPreformattedStyleGroup" { result.classes.insert("code-block") }
        if isFence(node) {
            // The language title is a bare text sibling of the token group.
            result.children = node.children.filter { $0.role != "AXStaticText" && !$0.classes.contains("sticky") }
            result.unloadedCode = result.children.isEmpty && node.subrole == "AXEmptyGroup"
        }
        result.children = result.children.map(normalize)
        return result
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        func blocks(_ node: Node) -> [Node] {
            guard user(node) || agent(node) || quote(node) else { return [node] }
            return WebChatPane.paragraphs(node).flatMap(blocks)
        }
        let messages = turns.map { turn in
            var result = turn
            result.content = turn.content.map(normalize).flatMap(blocks)
            return result
        }
        return Transcript(turns: messages, streaming: streaming, pane: pane, excluding: excluded)
    }

    /// The normal reply margin is only eight points wide. Use the blank
    /// part of its speaker row. The prompt has its own wider left margin.
    static func anchor(for line: CGRect, label: CGRect?, in viewport: CGRect) -> CGRect? {
        var anchor = line
        if let label {
            guard label.height >= 10, viewport.contains(label), label.maxY <= line.minY else { return nil }
            anchor.origin.x = label.maxX + 8 + MessageAnchors.buttonOffset
            anchor.origin.y = label.midY - anchor.height / 2
        } else {
            anchor.origin.x = viewport.minX + min(40, viewport.width * 0.1)
        }
        return anchor
    }
}
