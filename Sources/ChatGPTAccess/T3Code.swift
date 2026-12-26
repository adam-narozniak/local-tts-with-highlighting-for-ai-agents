import Foundation

/// T3's virtual list can omit the Markdown wrappers, row frames and content
/// lane entirely. Match the bubble or speaker heading inside a timeline,
/// never a Markdown preview, tool, or sidebar elsewhere in the web area.
enum T3Code: WebChatParser {
    static let activeActions: Set<String> = ["Stop generation", "Stopping", "Queue message", "Steer message"]

    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement {
        if node.isEditor { return .editor }
        if node.classes.contains("chat-scroll-to-bottom") { return .body }
        if excluded(node) { return .ignore }
        if isSpeaker(node) { return labels().contains("T3 Code") ? .speaker("T3 Code") : .ignore }
        if isComposer(node) { return .composer }
        return isBody(node) ? .body : .container
    }

    static func isComposer(_ node: Node) -> Bool {
        node.classes.contains("group/composer-stack")
    }

    static func isSpeaker(_ node: Node) -> Bool {
        node.role == "AXHeading" && node.classes.isSuperset(of: ["sr-only", "select-none"])
    }

    private static func isTimeline(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: [
            "messages-timeline-scroll", "overscroll-y-contain", "overflow-x-hidden"
        ])
    }

    private static func isBubble(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: [
            "relative", "min-w-0", "max-w-[80%]", "rounded-2xl", "text-message-foreground"
        ])
    }

    static func excluded(_ node: Node) -> Bool {
        if node.isEditor || node.isControl && !node.isLink { return true }
        if node.excluded && node.classes != ["outline-none"]
            && !["AXLandmarkComplementary", "AXTabPanel"].contains(node.subrole) { return true }
        return !node.classes.isDisjoint(with: [
            "invisible", "w-0", "chat-markdown-codeblock-header", "html-preview-lane",
            "tabular-nums", "katex", "katex-mathml", "xterm", "monaco-editor", "chat-scroll-to-bottom"
        ]) || node.classes.contains("sr-only") && !isSpeaker(node)
            || ["AXApplicationDialog", "AXAlertDialog", "AXDocumentMath"].contains(node.subrole)
    }

    /// Find a composer only at the nearest common ancestor of one timeline
    /// and one composer. Nested side conversations consume their own controls.
    static func panes(in window: Node) -> [WebChatPane] {
        var panes = [WebChatPane]()
        func visit(_ node: Node, inWeb: Bool) -> [Node] {
            let web = node.role == "AXWebArea"
            guard !web || !inWeb, !excluded(node), !node.isLink else { return [] }
            if inWeb, isComposer(node) { return [node] }
            if inWeb, isTimeline(node) {
                var pane = WebChatPane(viewport: node.id, container: node.id)
                for child in node.children { collect(child, into: &pane) }
                panes.append(pane)
                return []
            }
            let start = panes.count
            let inputs = node.children.flatMap { visit($0, inWeb: inWeb || web) }
            guard panes.count > start else { return web ? [] : inputs }
            if panes.count == start + 1,
               let overlay = node.children.first(where: { $0.classes.contains("chat-scroll-to-bottom") }) {
                panes[start].jumpOverlay = overlay.id
            }
            if panes.count == start + 1, panes[start].footer == nil, inputs.count == 1 {
                let input = inputs[0]
                panes[start].container = node.id
                panes[start].footer = input.id
                if panes[start].column == nil { panes[start].column = input.id }
                inspectComposer(input, in: &panes[start])
            }
            return []
        }
        _ = visit(window, inWeb: false)
        return panes
    }

    private static func inspectComposer(_ node: Node, in pane: inout WebChatPane) {
        if node.isEditor { pane.editors.append(node.id); return }
        if node.role == "AXButton", activeActions.contains(node.text) { pane.streaming = true; return }
        guard !excluded(node), !isTimeline(node), node.role != "AXWebArea" else { return }
        for child in node.children { inspectComposer(child, in: &pane) }
    }

    private static func collect(_ node: Node, into pane: inout WebChatPane) {
        guard !excluded(node), !node.isLink, !isTimeline(node), !isComposer(node),
              node.role != "AXWebArea", node.subrole != "AXLandmarkRegion" else { return }
        if isBubble(node) {
            var turn = Transcript.Blocks(id: node.id, role: .user)
            for child in node.children { prompt(child, into: &turn) }
            pane.turns.append(turn)
            return
        }
        if node.classes.isSuperset(of: ["min-w-0", "px-1", "py-0.5"]),
           node.children.contains(where: { isSpeaker($0) && $0.text == "T3 Code" }) {
            if pane.column == nil { pane.column = node.id }
            var turn = Transcript.Blocks(id: node.id, role: .assistant)
            for child in node.children where !isSpeaker(child) && !excluded(child) {
                if child.role == "AXGroup", child.classes.isEmpty || isMarkdown(child) {
                    turn.content.append(child)
                }
            }
            pane.turns.append(turn)
            return
        }
        if node.classes.contains("chat-content-lane") { pane.column = node.id }
        for child in node.children { collect(child, into: &pane) }
    }

    private static func prompt(_ node: Node, into turn: inout Transcript.Blocks) {
        guard !excluded(node), !node.isLink, !isSpeaker(node), node.role != "AXWebArea",
              !isBubble(node), !isTimeline(node) else { return }
        if node.classes.contains("user-message-markdown") || node.classes == ["relative"]
            || node.classes.isSuperset(of: ["relative", "max-h-44", "overflow-hidden"]) {
            turn.content.append(node)
            return
        }
        for child in node.children { prompt(child, into: &turn) }
    }

    private static func isMarkdown(_ node: Node) -> Bool {
        node.classes.contains("chat-markdown") || node.classes == ["outline-none"]
    }

    private static func isBody(_ node: Node) -> Bool {
        isMarkdown(node) || node.classes.contains("user-message-markdown")
    }

    private static func markCode(_ node: Node) -> Node {
        var result = node
        if !node.classes.isDisjoint(with: ["chat-markdown-shiki", "chat-markdown-codeblock", "diffs"])
            || node.subrole == "AXPreformattedStyleGroup" {
            result.classes.insert("code-block")
        }
        result.children = node.children.map(markCode)
        return result
    }

    static func clips(_ node: Node) -> Bool {
        node.classes.contains("diffs") || node.classes.contains("overflow-auto")
            || node.classes.isSuperset(of: ["overflow-hidden", "max-h-44"])
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        let messages = turns.map { turn in
            var result = turn
            result.content = turn.content.flatMap { body in
                var root = body
                while root.children.count == 1, let inner = root.children.first,
                      inner.role == "AXGroup", inner.subrole.isEmpty, isMarkdown(inner) || inner.classes.isEmpty {
                    root = inner
                }
                return WebChatPane.paragraphs(markCode(root))
            }
            return result
        }
        return Transcript(turns: messages, streaming: streaming, pane: pane, excluding: excluded)
    }
}
