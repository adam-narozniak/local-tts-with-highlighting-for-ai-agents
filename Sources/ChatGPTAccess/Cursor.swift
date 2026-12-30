import Foundation

/// Cursor's editor and sidebar both contain a composer-bar. Match the
/// rendered bubble to its Markdown section IDs before asking for any text.
enum Cursor: WebChatParser {
    static let activeActions: Set<String> = []

    // Cursor 2.4 uses the codicon debug-stop glyph. Chromium may flatten
    // the span into one piece of generated text with no DOM class.
    static let stopGlyph = "\u{ead7}"

    static func isRow(_ node: Node) -> Bool { node.classes.contains("composer-rendered-message") }
    static func tracksButton(_ node: Node) -> Bool { node.classes.contains("stop-button") }
    static func usesIdentifier(_ node: Node) -> Bool {
        isRow(node) || node.classes.contains("markdown-section")
    }

    private static func isTable(_ node: Node) -> Bool {
        node.role == "AXTable" && node.classes.contains("markdown-table")
    }

    private static func isPane(_ node: Node) -> Bool {
        node.classes.contains("composer-bar")
    }

    private static func isTimeline(_ node: Node) -> Bool {
        node.classes.contains("composer-messages-container")
    }

    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement {
        if node.isEditor { return .editor }
        if tracksButton(node) { return .body }
        if node.classes.contains("send-with-mode") { return .controlIcon(stopGlyph) }
        if node.classes.contains("anysphere-icon-button") { return .container }
        if excluded(node) { return .ignore }
        if isPane(node) { return .composer }
        if node.classes.contains("markdown-section") || node.classes.contains("aislash-editor-input-readonly")
            || isTable(node) { return .body }
        return .container
    }

    static func excluded(_ node: Node) -> Bool {
        if node.isEditor || node.isControl && !node.isLink
            || node.excluded && !["AXLandmarkComplementary", "AXTabPanel"].contains(node.subrole) { return true }
        return !node.classes.isDisjoint(with: [
            "monaco-editor", "xterm", "agent-sidebar", "inline-agent-tabs", "agent-tab",
            "composer-find-widget-container", "composer-tool-former-message", "composer-grouped-toolformer-message",
            "task-tool-call-content", "task-tool-call-expanded-content", "markdown-think", "think-content",
            "composer-create-plan-container", "composer-plan-markdown-container", "composer-summarization-message-text",
            "composer-diff-block", "composer-code-block-header", "anysphere-icon-button", "composer-pane-controls-feedback",
            "markdown-section-toolbar", "markdown-section-toolbar-internal", "katex", "sr-only", "hidden", "invisible"
        ]) || ["AXApplicationDialog", "AXAlertDialog", "AXDocumentMath"].contains(node.subrole)
    }

    static func panes(in window: Node) -> [WebChatPane] {
        var result = [WebChatPane]()
        var covered = false
        func visit(_ node: Node, inWeb: Bool) {
            let web = node.role == "AXWebArea"
            guard !web || !inWeb, !excluded(node), !node.isLink else { return }
            // Quick Chat floats over the workbench, with no margin for Play.
            if inWeb, !node.classes.isDisjoint(with: ["onboarding-v2-welcome-button", "quick-agent-conversation"]) {
                covered = true
                return
            }
            if inWeb, isPane(node) {
                if let pane = pane(in: node) { result.append(pane) }
                return
            }
            guard !isTimeline(node), !isRow(node) else { return }
            for child in node.children { visit(child, inWeb: inWeb || web) }
        }
        visit(window, inWeb: false)
        return covered ? [] : result
    }

    private static func pane(in root: Node) -> WebChatPane? {
        var timelines = [Node]()
        var editors = [String]()
        var active = false
        func visit(_ node: Node, send: Bool) {
            if node.isEditor {
                if node.classes.contains("aislash-editor-input") {
                    editors.append(node.id)
                }
                return
            }
            let button = send && node.classes.contains("anysphere-icon-button")
            guard !isPane(node), !isRow(node), button || !excluded(node), node.role != "AXWebArea" else { return }
            if isTimeline(node) { timelines.append(node); return }
            let sendMode = node.classes.contains("send-with-mode")
            if send && node.classes.contains("codicon-debug-stop") || sendMode && node.text == stopGlyph { active = true }
            for child in node.children { visit(child, send: send || sendMode) }
        }
        for child in root.children { visit(child, send: false) }
        // An empty split still owns focus. Otherwise a command issued in
        // New Chat would be sent to the only populated neighbor.
        guard timelines.count == 1, let timeline = timelines.first else {
            return WebChatPane(viewport: root.id, container: root.id, editors: editors)
        }
        var pane = WebChatPane(viewport: timeline.id, container: root.id, column: timeline.id,
                               editors: editors, streaming: active)
        var pinned: String?
        func collect(_ node: Node) {
            guard !excluded(node), !isTimeline(node), !isPane(node), node.role != "AXWebArea" else { return }
            if isRow(node) {
                if node.classes.contains("composer-sticky-human-message") {
                    pinned = node.id
                    pane.stickyPrompts.insert(node.id)
                }
                collectRow(node, in: &pane, pinned: &pinned)
                return
            }
            let pair = node.classes.contains("composer-human-ai-pair-container")
            if pair { pinned = nil }
            for child in node.children { collect(child) }
            if pair { pinned = nil }
        }
        for child in timeline.children { collect(child) }
        return pane
    }

    private static func collectRow(_ row: Node, in pane: inout WebChatPane, pinned: inout String?) {
        guard row.identifier.hasPrefix("bubble-") else { return }
        let token = row.identifier.dropFirst("bubble-".count)
        guard !token.isEmpty else { return }
        var prompts = [Node](), reply = [Node]()
        var stop = false
        var editsOnClick = false
        func visit(_ node: Node, prompt: String?) {
            if tracksButton(node) { stop = true; return }
            guard !excluded(node), !isRow(node), !isPane(node), !isTimeline(node), node.role != "AXWebArea" else { return }
            if let prompt, node.classes.contains("aislash-editor-input-readonly") {
                prompts.append(node)
                pane.clips[node.id] = prompt
                return
            }
            if node.classes.contains("markdown-section") {
                let parts = node.identifier.split(separator: "-")
                if node.identifier.hasPrefix("markdown-section-"), parts.count >= 4,
                   parts[parts.count - 2] == token, let index = parts.last, Int(index) != nil {
                    reply.append(node)
                }
                return
            }
            // Chromium can lift the table out of its section entirely.
            if isTable(node) { reply.append(node); return }
            let human = node.classes.contains("composer-human-message")
            if human && !node.classes.contains("unclickable") { editsOnClick = true }
            let bubble = human ? node.id : prompt
            for child in node.children { visit(child, prompt: bubble) }
        }
        for child in row.children { visit(child, prompt: nil) }
        if !prompts.isEmpty {
            if stop { pane.streaming = true }
            if pinned != row.id { pinned = nil }
            pane.turns.append(.init(id: row.id, role: .user, content: prompts, ownsClicks: editsOnClick))
        } else if !reply.isEmpty {
            pane.pinnedAbove[row.id] = pinned
            pane.turns.append(.init(id: row.id, role: .assistant, content: reply))
        }
    }

    static func contentColumn(in viewport: CGRect) -> CGRect {
        viewport.insetBy(dx: 18, dy: 0)
    }

    static func clips(_ node: Node) -> Bool {
        !node.classes.isDisjoint(with: ["composer-code-block-content", "markdown-table", "aislash-editor-input-readonly"])
    }

    private static func normalize(_ node: Node) -> Node {
        var result = node
        // Linked inline code replaces its markdown-link parent. Ordinary
        // inline code is exposed as AXStaticText.
        if node.role == "AXGroup",
           !node.classes.isDisjoint(with: ["markdown-link", "markdown-citation-link", "markdown-inline-code"]) {
            result = Node(id: node.id, role: "AXLink")
        }
        if !node.classes.isDisjoint(with: ["composer-message-codeblock", "composer-code-block-container", "composer-code-block-content",
                                          "markdown-block-code", "markdown-block-code-slash-edit"]) {
            result.classes.insert("code-block")
        }
        if node.classes.contains("slim-code-line-content") { result.classes.insert("cm-line") }
        result.children = node.children.map(normalize)
        if isTable(node) {
            // The <thead> group contains rows, the duplicate column headers
            // near the end contain cells only.
            result.children = result.children.flatMap { child in
                child.role == "AXRow" ? [child] : child.children.filter { $0.role == "AXRow" }
            }
        }
        return result
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        let messages = turns.map { turn in
            var result = turn
            result.content = turn.content.map(normalize).flatMap(WebChatPane.paragraphs)
            return result
        }
        return Transcript(turns: messages, streaming: streaming, pane: pane, excluding: excluded)
    }
}
