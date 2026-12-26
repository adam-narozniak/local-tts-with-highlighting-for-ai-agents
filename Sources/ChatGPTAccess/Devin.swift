import Foundation

/// A visible session can be the editor's chat, a tab, or one of several
/// workspace panes. The composer can be outside the scroll view entirely.
struct WebChatPane {
    let viewport: String
    var container: String
    var column: String?
    var header: String?
    var topInset: CGFloat = 0
    var footer: String?
    var editors = [String]()
    var streaming = false
    var turns = [Transcript.Blocks]()
    var clips = [String: String]()
}

enum Devin {
    static func excluded(_ node: Node) -> Bool {
        if node.isEditor || node.isControl && !node.isLink
            || node.excluded && node.subrole != "AXTabPanel" && node.subrole != "AXLandmarkComplementary" { return true }
        if ["AXApplicationDialog", "AXAlertDialog", "AXDocumentMath"].contains(node.subrole) { return true }
        return !node.classes.isDisjoint(with: [
            "hidden", "invisible", "[content-visibility:hidden]", "sr-only", "opacity-65",
            "katex", "katex-mathml", "monaco-editor", "xterm", "terminal-wrapper",
            "ws-onb-root"
        ])
    }

    static func isEditor(_ node: Node) -> Bool {
        node.isEditor || node.classes.isSuperset(of: ["notranslate", "caret-text-primary", "outline-none"])
    }

    static func isRow(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: ["group/message-wrapper", "group/actions-host"])
    }

    static func speaker(_ label: String, in row: Node) -> ChatRole? {
        if label == "User message" { return .user }
        if label == "Devin message" { return .assistant }
        // A named agent replaces "Devin" in the English accessibility label.
        // The reply row has its own gap and lacks the prompt alignment classes.
        let suffix = " message"
        guard row.classes.contains("gap-1"), row.classes.isDisjoint(with: ["pt-0.5", "ml-auto", "mr-0"]),
              label.hasSuffix(suffix), !label.dropLast(suffix.count).allSatisfy(\.isWhitespace) else { return nil }
        return .assistant
    }

    /// The history box includes the responsive inner gutter on both sides.
    /// Only use that guaranteed space, even if an avatar adds more indentation.
    static func contentColumn(in history: CGRect) -> CGRect {
        let gutter = min(36, max(16, history.width / 2 - 188))
        return history.insetBy(dx: gutter, dy: 0)
    }

    static func isProse(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: ["prose-main", "prose-ds"])
    }

    static func isComposer(_ node: Node) -> Bool {
        node.classes.contains("group/ticket-drop") || node.subrole == "AXLandmarkRegion"
            && node.classes.isSuperset(of: ["pb-2", "pt-2"])
    }

    static func isViewport(_ node: Node) -> Bool {
        node.role == "AXGroup" && node.classes.isSuperset(of: [
            "overscroll-y-contain", "overflow-x-hidden", "[contain:layout_size]", "[overflow-anchor:none]"
        ])
    }

    /// Associate siblings at their nearest common ancestor. Never donate an
    /// editor or Stop button to a pane across a split or a hidden session.
    static func panes(in window: Node) -> [WebChatPane] {
        var result = [WebChatPane]()
        func visit(_ node: Node, inWeb: Bool, topInset: CGFloat) -> [Node] {
            let web = node.role == "AXWebArea"
            guard !web || !inWeb, !excluded(node), !isEditor(node), !node.isLink else { return [] }
            if inWeb, isComposer(node) { return [node] }
            if inWeb, isViewport(node) {
                guard let history = history(in: node) else { return [] }
                var pane = WebChatPane(viewport: node.id, container: node.id, column: history.id, topInset: topInset)
                collect(history, in: &pane)
                result.append(pane)
                return []
            }
            guard !isProse(node), !isRow(node) else { return [] }
            let start = result.count
            let inset = node.classes.compactMap { name -> CGFloat? in
                let prefix = "[--chat-header-clearance:"
                guard name.hasPrefix(prefix), name.hasSuffix("px]"),
                      let value = Int(name.dropFirst(prefix.count).dropLast(3)), value >= 0 else { return nil }
                return CGFloat(value)
            }.first ?? topInset
            let composers = node.children.flatMap { visit($0, inWeb: inWeb || web, topInset: inset) }
            guard result.count > start else { return web ? [] : composers }
            if result.count == start + 1, composers.count == 1, result[start].footer == nil {
                result[start].container = node.id
                result[start].footer = composers[0].id
                inspectComposer(composers[0], in: &result[start])
            }
            return []
        }
        _ = visit(window, inWeb: false, topInset: 0)
        return result
    }

    private static func history(in node: Node) -> Node? {
        guard !excluded(node), !node.isLink, node.role != "AXWebArea", !isRow(node) else { return nil }
        if node.classes.isSuperset(of: ["message-history", "@container/chat-history-container"]) { return node }
        for child in node.children where !isViewport(child) {
            if let history = history(in: child) { return history }
        }
        return nil
    }

    private static func inspectComposer(_ node: Node, in pane: inout WebChatPane) {
        if isEditor(node) { pane.editors.append(node.id); return }
        if node.role == "AXButton", node.text == "Stop Devin" { pane.streaming = true; return }
        guard !excluded(node), node.role != "AXWebArea", !isViewport(node) else { return }
        for child in node.children { inspectComposer(child, in: &pane) }
    }

    private static func collect(_ node: Node, in pane: inout WebChatPane) {
        guard !excluded(node), !isEditor(node), !node.isLink, node.role != "AXWebArea",
              !isComposer(node), !isViewport(node) else { return }
        if node.classes.isSuperset(of: ["sticky", "top-0"]) { pane.header = node.id; return }
        if isRow(node) {
            guard let role = speaker(node.text, in: node) else { return }
            var turn = Transcript.Blocks(id: node.id, role: role)
            for child in node.children {
                collectBody(child, turn: &turn, clips: &pane.clips, rowChild: true)
            }
            pane.turns.append(turn)
            return
        }
        for child in node.children { collect(child, in: &pane) }
    }

    private static func collectBody(_ node: Node, turn: inout Transcript.Blocks, clips: inout [String: String],
                                    inMessage: Bool = false, clip: String? = nil,
                                    rowChild: Bool = false, split: Bool = false) {
        guard !excluded(node), !isEditor(node), !isRow(node), !node.isLink, node.role != "AXWebArea",
              !isComposer(node), !isViewport(node), !node.classes.contains("sticky") else { return }
        // A wide table can be a direct child of the row or nested between
        // segments of one message. Chromium may omit all its layout wrappers.
        if node.role == "AXTable" {
            if rowChild || inMessage || split {
                turn.content.append(node)
                clips[node.id] = clip
            }
            return
        }
        if isProse(node) {
            guard inMessage else { return }
            turn.content.append(node)
            clips[node.id] = clip
            return
        }
        let body = node.classes.isSuperset(of: [
            "relative", "min-w-0", "flex-1", "[overflow-wrap:anywhere]", "chat-default-tall-lines:leading-[22px]"
        ])
        let fold = node.classes.contains("group/collapsible")
        let split = split || (rowChild || inMessage)
            && node.classes.isSuperset(of: ["flex", "min-w-0", "flex-col", "gap-1"])
        let clipping = fold ? node.id : clip
        let start = turn.content.count
        for child in node.children {
            let table = split && child.classes == ["min-w-0"]
            let wrapper = child.classes.contains("transcript-actions-anchor")
                || child.classes.isSuperset(of: ["contents", "select-auto"])
            collectBody(child, turn: &turn, clips: &clips, inMessage: inMessage || body || table,
                        clip: clipping, split: split && wrapper)
        }
        // Chromium can flatten the prose div into the body or folding container.
        if body || inMessage && fold, turn.content[start...].allSatisfy({ $0.role == "AXTable" }) {
            turn.content.removeSubrange(start...)
            turn.content.append(node)
            clips[node.id] = clipping
        }
    }

    static func isFence(_ node: Node) -> Bool {
        node.subrole == "AXPreformattedStyleGroup"
            || node.subrole == "AXCodeStyleGroup" && node.classes.contains("block")
    }

    /// Electron can expose all syntax tokens as siblings with no line
    /// separators. Use unclipped glyph bounds so scrolling preserves offsets.
    static func groupCodeLines(in node: inout Node, bounds: (String) -> CGRect?) {
        guard isFence(node), node.children.count > 1,
              node.children.allSatisfy({ $0.role == "AXStaticText" && !$0.text.contains("\n") }) else { return }
        var lines = [Node]()
        var baseline: CGRect?
        for token in node.children {
            guard let box = bounds(token.id), !box.isEmpty else { return }
            let sameLine = baseline.map { ($0.minY..<$0.maxY).contains(box.midY) } ?? false
            if !sameLine {
                lines.append(Node(id: token.id, role: "AXGroup", classes: ["cm-line"]))
                baseline = box
            }
            lines[lines.count - 1].children.append(token)
        }
        if lines.count > 1 { node.children = lines }
    }

    private static func markCode(_ node: Node) -> Node {
        var result = node
        if isFence(node) { result.classes.insert("code-block") }
        if node.classes.isSuperset(of: ["shiki-colors", "pl-5"]) {
            result.classes.insert("cm-line")
        }
        result.children = node.children.map(markCode)
        return result
    }

    // Keep consecutive inline runs together when Chromium omits the paragraph.
    // A bare AXCodeStyleGroup at the top level would otherwise start a fence.
    private static func paragraphs(_ body: Node) -> [Node] {
        if body.role == "AXTable" { return [body] }
        var blocks = [Node]()
        var inline = [Node]()
        func flush() {
            guard let first = inline.first else { return }
            blocks.append(Node(id: first.id, role: "AXGroup", children: inline))
            inline.removeAll()
        }
        for child in body.children {
            if child.role == "AXStaticText" || child.isLink
                || child.subrole.hasSuffix("StyleGroup") && !child.isCodeBlock {
                inline.append(child)
            } else {
                flush()
                blocks.append(child)
            }
        }
        flush()
        return blocks
    }

    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane = .main) -> Transcript {
        let messages = turns.map { turn in
            var result = turn
            result.content = turn.content.map(markCode).flatMap(paragraphs)
            return result
        }
        return Transcript(turns: messages, streaming: streaming, pane: pane, excluding: excluded)
    }
}
