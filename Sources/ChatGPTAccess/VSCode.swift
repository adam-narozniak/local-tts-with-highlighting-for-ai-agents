import Foundation

/// VS Code's integrated Chat view and Chat Editor share a virtual Monaco
/// list. The outer row's accessible name mixes speech, tools and key hints.
/// Follow the actual Markdown children instead.
enum VSCode: WebChatParser {
    static let activeActions: Set<String> = []

    static func usesIdentifier(_ node: Node) -> Bool { node.classes.contains("monaco-list-row") }
    static func tracksButton(_ node: Node) -> Bool { node.classes.contains("chat-scroll-down") }
    private static func isRail(_ node: Node) -> Bool {
        node.classes.contains("prompt-timeline-rail-gutter")
    }
    private static func session(_ node: Node) -> Bool { node.classes.contains("interactive-session") }
    private static func timeline(_ node: Node) -> Bool { node.classes.contains("interactive-list") }
    private static func input(_ node: Node) -> Bool { node.classes.contains("interactive-input-part") }
    private static func progress(_ node: Node) -> Bool {
        node.classes.contains("chat-sticky-progress") && node.classes.isDisjoint(with: ["hidden", "invisible"])
    }
    private static func markdown(_ node: Node) -> Bool {
        node.classes.isSuperset(of: ["chat-markdown-part", "rendered-markdown"])
    }

    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement {
        if progress(node) { return .container }
        if isRail(node) || tracksButton(node) || node.classes.contains("chat-working-progress") { return .body }
        if node.isEditor || node.classes.contains("monaco-editor") { return .editor }
        if excluded(node) { return .ignore }
        if input(node) { return .composer }
        return markdown(node) ? .body : .container
    }

    static func excluded(_ node: Node) -> Bool {
        if node.isEditor || node.isControl && !node.isLink
            || node.excluded && !["AXLandmarkComplementary", "AXTabPanel"].contains(node.subrole) { return true }
        return ["AXApplicationDialog", "AXAlertDialog", "AXDocumentMath"].contains(node.subrole)
            || !node.classes.isDisjoint(with: [
                "monaco-editor", "xterm", "inline-chat", "inline-chat-widget", "quick-input-widget",
                "chat-welcome-view-container", "chat-sticky-progress", "chat-system-notification-response",
                "pending-request", "scheduled-request", "system-initiated-request", "editing-input",
                "chat-request-text", "chat-request-origin", "chat-request-inline-attachment",
                "chat-used-context", "progress-container", "chat-working-progress-anchor",
                "chat-footer-details", "checkpoint-container", "chat-attachments-container",
                "chat-output-code-block", "tool-output-part", "interactive-result-code-block",
                "codicon", "katex", "hidden", "invisible", "sr-only"
            ]) || node.classes.contains {
                $0.hasPrefix("chat-tool-") || $0.hasPrefix("chat-thinking") || $0.hasPrefix("chat-confirmation")
                    || $0.hasPrefix("chat-codeblock-pill")
            }
    }

    static func panes(in window: Node) -> [WebChatPane] {
        var result = [WebChatPane]()
        func visit(_ node: Node, inWeb: Bool) {
            let web = node.role == "AXWebArea"
            guard !web || !inWeb, !excluded(node), !node.isLink else { return }
            if inWeb, session(node) {
                result.append(pane(in: node))
                return
            }
            guard !markdown(node), !timeline(node) else { return }
            for child in node.children { visit(child, inWeb: inWeb || web) }
        }
        visit(window, inWeb: false)
        return result
    }

    private static func pane(in root: Node) -> WebChatPane {
        var lists = [Node]()
        var editors = [String]()
        var rail: String?
        var footer: String?
        // The empty slot reserves height even while transparent. A working
        // indicator can float there above the list or the composer.
        func trackProgress(_ node: Node) -> Bool {
            guard progress(node) else { return false }
            if node.children.contains(where: { $0.classes.contains("chat-working-progress") }) {
                footer = node.id
            }
            return true
        }
        func locate(_ node: Node, inInput: Bool) {
            if trackProgress(node) { return }
            if isRail(node) { rail = node.id; return }
            if inInput && (node.isEditor || node.classes.contains("monaco-editor")) {
                editors.append(node.id)
                return
            }
            guard !excluded(node), !session(node), !markdown(node), node.role != "AXWebArea" else { return }
            if timeline(node) { lists.append(node); return }
            for child in node.children { locate(child, inInput: inInput || input(node)) }
        }
        for child in root.children { locate(child, inInput: false) }
        // New Chat has no list. Keep it as a command destination so a
        // neighbor's conversation is never selected on its behalf.
        guard lists.count == 1, let list = lists.first else {
            return WebChatPane(viewport: root.id, container: root.id, editors: editors)
        }
        var pane = WebChatPane(viewport: list.id, container: root.id, column: list.id, editors: editors)
        pane.timelineRail = rail
        pane.jumpOverlay = list.children.first(where: tracksButton)?.id
        var rows = [Int: Row]()
        func collect(_ node: Node) {
            if trackProgress(node) { return }
            guard !excluded(node), !session(node), !timeline(node), !input(node), !markdown(node),
                  node.role != "AXWebArea" else { return }
            if usesIdentifier(node) {
                guard let row = Row(node) else { return }
                // Sticky copies carry the same DOM ID as the regular row.
                // Keep one identity while taking geometry from the visible copy.
                if let previous = rows[row.index] {
                    guard row.sticky != previous.sticky else { return }
                    var visible = row.sticky ? row : previous
                    let original = row.sticky ? previous : row
                    var turn = original.turn
                    turn.content = visible.turn.content
                    // The pinned preview hides every paragraph after the
                    // first. Load the full body as well if still mounted.
                    if turn.role == .user, turn.content.count == 1,
                       turn.content[0].classes.contains("chat-request-has-more"),
                       original.turn.content.count == 1, let body = original.turn.content.first {
                        turn.content.append(body)
                        pane.clips[body.id] = original.element
                        pane.pinnedAboveBody[body.id] = visible.element
                    }
                    visible.turn = turn
                    rows[row.index] = visible
                } else {
                    rows[row.index] = row
                }
                return
            }
            for child in node.children { collect(child) }
        }
        for child in list.children { collect(child) }
        pane.footer = footer
        var pinned: String?
        for row in rows.values.sorted(by: { $0.index < $1.index }) {
            var turn = row.turn
            if turn.role == .user {
                // Monaco drops the original prompt when it scrolls out of
                // view. Its reply survives the handoff to the sticky copy.
                if let reply = rows[row.index + 1], reply.turn.role == .assistant {
                    turn = Transcript.Blocks(id: reply.turn.id + ":prompt", role: .user,
                                             content: turn.content, ownsClicks: turn.ownsClicks)
                }
                pinned = row.sticky ? row.element : nil
                if row.sticky { pane.stickyPrompts.insert(turn.id) }
                for body in turn.content where pane.clips[body.id] == nil { pane.clips[body.id] = row.element }
            } else {
                pane.pinnedAbove[turn.id] = pinned
            }
            pane.turns.append(turn)
            pane.streaming = row.loading
        }
        return pane
    }

    private struct Row {
        let index: Int
        let element: String
        let sticky: Bool
        var turn: Transcript.Blocks
        let loading: Bool

        init?(_ row: Node) {
            let parts = row.identifier.split(separator: "_")
            guard parts.count == 4, parts[0] == "list", parts[1] == "id",
                  Int(parts[2]) != nil, let position = Int(parts[3]), (0..<Int.max).contains(position) else { return nil }
            let request = row.classes.contains("request")
            guard request != row.classes.contains("response") else { return nil }
            let kind = request ? "interactive-request" : "interactive-response"
            var message = Transcript.Blocks(id: row.id + ":" + String(position), role: request ? .user : .assistant)
            var found = false, active = false
            func visit(_ node: Node, inItem: Bool) {
                guard !excluded(node), !usesIdentifier(node), !session(node), !timeline(node), !input(node),
                      node.role != "AXWebArea" else { return }
                if node.classes.contains("interactive-item-container") {
                    guard !inItem, node.classes.contains(kind) else { return }
                    found = true
                    active = node.classes.contains("chat-response-loading")
                    for child in node.children { visit(child, inItem: true) }
                } else if markdown(node) {
                    if inItem {
                        message.content.append(node)
                        if request && node.classes.contains("clickable") { message.ownsClicks = true }
                    }
                } else if !inItem || node.classes.isEmpty || node.classes.contains("value") {
                    for child in node.children { visit(child, inItem: inItem) }
                }
            }
            for child in row.children { visit(child, inItem: false) }
            guard found else { return nil }
            index = position
            element = row.id
            sticky = row.classes.contains("monaco-tree-sticky-row")
            turn = message
            loading = !request && active
        }
    }

    /// The prompt can be right-aligned, while the reply starts 16–24 pt
    /// inside the list. Keep the button in the smaller shared margin.
    static func contentColumn(in viewport: CGRect) -> CGRect {
        viewport.insetBy(dx: 16, dy: 0)
    }

    static func clips(_ node: Node) -> Bool {
        node.role == "AXTable" || node.classes.contains("rendered-markdown-table-scroll-wrapper")
    }

    private static func normalize(_ node: Node) -> Node {
        var result = node
        let file = node.classes.contains("chat-inline-anchor-widget")
        let resource = node.classes.contains("chat-resource-widget")
        if file || resource { result = Node(id: node.id, role: "AXLink") }
        if node.subrole == "AXPreformattedStyleGroup" { result.classes.insert("code-block") }
        // Generated spacing before @participants has no bounds. Anchoring
        // there can move Play off the prompt and onto a different row.
        result.children = node.children.filter {
            !(file && $0.classes.contains("icon")) &&
                !(resource && $0.role == "AXStaticText" && $0.text == "\u{200b}")
        }.map(normalize)
        // The sticky preview appends a CSS ellipsis as a separate leaf.
        if node.classes.contains("chat-request-has-more"), !result.children.isEmpty,
           let suffix = result.children[0].children.last, suffix.role == "AXStaticText", suffix.text == "…" {
            result.children[0].children.removeLast()
        }
        return result
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        let messages = turns.map { turn in
            var result = turn
            let bodies = turn.content.map(normalize).map(WebChatPane.paragraphs)
            if turn.role == .user, bodies.count == 2, turn.content[0].classes.contains("chat-request-has-more") {
                // Use the copy's source IDs only for a matching prefix.
                // Never splice a stale revision into the original prompt.
                let preview = bodies[0], full = bodies[1]
                result.content = full
                if preview.elementsEqual(full.prefix(preview.count), by: sameContent) {
                    result.content.replaceSubrange(preview.indices, with: preview)
                }
            } else {
                result.content = bodies.flatMap { $0 }
            }
            return result
        }
        return Transcript(turns: messages, streaming: streaming, pane: pane, excluding: excluded)
    }

    private static func sameContent(_ a: Node, _ b: Node) -> Bool {
        a.role == b.role && a.subrole == b.subrole && a.text.utf16.elementsEqual(b.text.utf16)
            && a.children.elementsEqual(b.children, by: sameContent)
    }
}
