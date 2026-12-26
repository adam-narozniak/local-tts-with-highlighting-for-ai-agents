import Foundation
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String>, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: classes, children: children)
}

private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func markdown(_ id: String, _ children: [Node], clickable: Bool = false) -> Node {
    var classes: Set<String> = ["chat-markdown-part", "rendered-markdown"]
    if clickable { classes.insert("clickable") }
    return group(id, classes, children)
}

private func row(_ index: Int, _ speaker: String, _ children: [Node],
                 loading: Bool = false, pinned: Bool = false) -> Node {
    let id = (pinned ? "clone-" : "row-") + String(index)
    var outer: Set<String> = ["monaco-list-row", speaker]
    if pinned { outer.insert("monaco-tree-sticky-row") }
    var inner: Set<String> = ["interactive-item-container", "editing-session", "interactive-" + speaker]
    if loading { inner.formUnion(["chat-response-loading", "chat-most-recent-response"]) }
    let item = group(id + "-item", inner, children)
    return Node(id: id, role: "AXGroup", classes: outer,
                children: [group(id + "-tree", ["monaco-tl-row"], [item])], identifier: "list_id_7_\(index)")
}

private func prompt(_ index: Int, pinned: Bool = false) -> Node {
    let id = (pinned ? "pinned-" : "prompt-") + String(index)
    let line = group(id + "-line", [], [text(id + "-value", "Again?")])
    return row(index, "request", [markdown(id, [line], clickable: true)], pinned: pinned)
}

private func session(_ id: String, _ rows: [Node], pinned: Node? = nil) -> Node {
    var items = [group(id + "-rows", ["monaco-list-rows"], rows)]
    if let pinned { items.append(group(id + "-sticky", ["monaco-tree-sticky-container"], [pinned])) }
    let list = Node(id: id + "-list", role: "AXList", subrole: "AXContentList",
                    classes: ["monaco-list", "list_id_7"], children: items)
    let area = rows.isEmpty
        ? group(id + "-welcome", ["chat-welcome-view-container"], [text(id + "-label", "New chat")])
        : group(id + "-history", ["interactive-list", "chat-list-at-bottom"], [list])
    let draft = Node(id: id + "-draft", role: "AXTextArea", classes: ["native-edit-context"], text: "Draft")
    let input = group(id + "-input", ["interactive-input-part"], [group(id + "-editor", ["monaco-editor"], [draft])])
    return group(id, ["interactive-session", "prompt-timeline-host", "prompt-timeline-with-gutter"], [area, input])
}

private func panes(_ sessions: [Node]) -> [WebChatPane] {
    VSCode.panes(in: Node(id: "window", role: "AXWindow", children: [
        Node(id: "web", role: "AXWebArea", children: sessions)
    ]))
}

@Test func vsCodeOrdersRecycledRowsAndReadsPinnedPromptOnce() throws {
    #expect(ChatApp(rawValue: "com.microsoft.VSCode") == .vsCode)
    #expect(ChatApp(rawValue: "com.microsoft.VSCode.helper") == nil)
    let first = row(9, "response", [markdown("one", [text("a", "First.")])])
    let last = row(11, "response", [markdown("two", [text("b", "Second.")])])
    let pane = try #require(panes([session("panel", [last, prompt(10), first, prompt(8)],
                                           pinned: prompt(8, pinned: true))]).first)
    let result = VSCode.transcript(pane.turns, streaming: pane.streaming)
    #expect(result.passages.map(\.message.role) == [.user, .assistant, .user, .assistant])
    #expect(result.passages.map(\.message.text) == ["Again?", "First.", "Again?", "Second."])
    #expect(result.passages.filter { $0.message.role == .user }.flatMap(\.runs).allSatisfy { $0.isLink })
    #expect(!result.isStreaming)
}

@Test func vsCodePreservesInlineUTF16RangesAndReadsTableCellsOnce() throws {
    let symbol = Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("code", "x")])
    let link = Node(id: "url", role: "AXLink", children: [text("caption", "guide")])
    let line = group("line", [], [text("start", "🧭 Use "), symbol, text("in", " in "), link, text("end", ".")])
    let label = Node(id: "h", role: "AXCell", children: [text("name", "Order")])
    let value = Node(id: "v", role: "AXCell", children: [text("item", "First")])
    let table = Node(id: "table", role: "AXTable", children: [
        Node(id: "head", role: "AXRow", children: [label]), Node(id: "body", role: "AXRow", children: [value]),
        Node(id: "column", role: "AXColumn", children: [label, value]), group("duplicate", [], [label])
    ], columnHeaders: ["h"])
    let answer = row(1, "response", [markdown("response", [line, table])])
    let pane = try #require(panes([session("panel", [answer])]).first)
    let passage = try #require(VSCode.transcript(pane.turns, streaming: false).passages.first)
    #expect(passage.message.text == "🧭 Use x in guide.\nOrder\nFirst")
    #expect(passage.message.codeRanges.isEmpty)
    #expect(passage.runs.filter(\.isLink).map(\.range) == [NSRange(location: 12, length: 5)])
    #expect(passage.selected("x in guide")?.runs.map(\.sourceID) == ["code", "in", "caption"])
    #expect(passage.message.tables.map(\.range) == [NSRange(location: 19, length: 11)])
}

@Test func vsCodeKeepsToolOutputAndEmbeddedEditorsOutOfSpeech() throws {
    let editor = group("fence", ["interactive-result-code-block"], [
        group("code-editor", ["monaco-editor"], [text("file", "Source")]),
        group("toolbar", ["interactive-result-code-block-toolbar"], [text("copy", "Copy")])
    ])
    let answer = row(1, "response", [
        group("header", ["header"], [text("author", "Assistant")]),
        group("thinking", ["chat-thinking-box"], [markdown("thought", [text("reason", "Reasoning")])]),
        group("tools", ["chat-tool-invocation-part"], [markdown("tool", [text("output", "Tool output")])]),
        group("attachment", ["chat-attached-context"], [text("attachment-label", "Document")]),
        markdown("message", [group("line", [], [text("answer", "Done.")]), editor]),
        group("footer", ["chat-footer-details"], [text("stamp", "10:00")])
    ])
    let pane = try #require(panes([session("panel", [answer])]).first)
    #expect(VSCode.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["Done."])
}

@Test func vsCodeRetainsEmptySplitBesideGeneratingReply() throws {
    let reply = row(1, "response", [markdown("body", [text("answer", "Growing")])], loading: true)
    let found = panes([session("editor", [prompt(0), reply]), session("empty", [])])
    #expect(found.count == 2)
    let active = try #require(found.first { $0.container == "editor" })
    let empty = try #require(found.first { $0.container == "empty" })
    let result = VSCode.transcript(active.turns, streaming: active.streaming)
    #expect(result.isStreaming)
    #expect(result.passages.map(\.message.text) == ["Again?", "Growing"])
    #expect(empty.turns.isEmpty && !empty.streaming)
}

@Test func vsCodeIdentifiesHistoryBesideTheListAndJumpInsideIt() throws {
    var chat = session("main", [prompt(0)])
    let jump = Node(id: "jump", role: "AXButton", classes: ["monaco-button", "chat-scroll-down"])
    let rail = Node(id: "rail", role: "AXToolbar", classes: ["prompt-timeline-rail-gutter"])
    chat.children[0].children.append(jump)
    chat.children.append(rail)
    let pane = try #require(panes([chat]).first)
    #expect(pane.timelineRail == "rail" && pane.jumpOverlay == "jump")
    #expect(VSCode.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["Again?"])
}

@Test func vsCodeKeepsIdentityAsPinnedPromptReplacesUnmountedRow() throws {
    let reply = row(1, "response", [markdown("reply", [text("a", "One")])])
    let copy = prompt(0, pinned: true)
    let regular = try #require(panes([session("panel", [prompt(0), reply])]).first)
    let both = try #require(panes([session("panel", [prompt(0), reply], pinned: copy)]).first)
    let pinned = try #require(panes([session("panel", [reply], pinned: copy)]).first)
    let original = try #require(regular.turns.first)
    #expect(both.turns.map(\.id) == regular.turns.map(\.id))
    #expect(pinned.turns.map(\.id) == regular.turns.map(\.id))
    #expect(pinned.stickyPrompts == [original.id])
    #expect(pinned.clips["pinned-0"] == "clone-0")
    #expect(pinned.turns.first?.ownsClicks == true)
    let different = Node(id: "another-reply", role: reply.role, classes: reply.classes,
                         children: reply.children, identifier: reply.identifier)
    let other = try #require(panes([session("panel", [different], pinned: copy)]).first)
    #expect(other.turns.first?.id != original.id)
}

@Test func vsCodeAnchorsAddressedPromptAtVisibleParticipant() throws {
    let mention = group("widget", ["chat-resource-widget"], [
        text("spacing", "\u{200b}"), text("participant", "@sample")
    ])
    let line = group("line", [], [mention, text("request", " Explain it")])
    let request = row(0, "request", [markdown("prompt", [line])])
    let pane = try #require(panes([session("panel", [request])]).first)
    let result = try #require(VSCode.transcript(pane.turns, streaming: false).passages.first)
    #expect(result.message.text == "@sample Explain it")
    #expect(result.runs.map(\.sourceID) == ["participant", "request"])
    #expect(result.runs.map(\.isLink) == [true, false])
}

@Test func vsCodeReservesBothEndsOfTheTimelineHandle() {
    let list = CGRect(x: 0, y: 0, width: 380, height: 300)
    func fits(center: CGFloat, handle: CGRect) -> Bool {
        let line = CGRect(x: VSCode.contentColumn(in: list).minX, y: center - 8, width: 130, height: 16)
        return MessageAnchors.buttonFrame(for: line, in: list, allowNarrow: true, avoiding: handle) != nil
    }
    for height: CGFloat in [12, 60] {
        let handle = CGRect(x: 4, y: 100, width: 16, height: height)
        #expect(!fits(center: handle.minY - 14, handle: handle))
        #expect(!fits(center: handle.minY + 5, handle: handle))
        #expect(!fits(center: handle.maxY + 14, handle: handle))
        #expect(fits(center: handle.maxY + 16, handle: handle))
        #expect(fits(center: handle.minY + 5, handle: handle.offsetBy(dx: 30, dy: 0)))
    }
}

@Test func vsCodeReadsFullMountedPromptWithShorterPinnedPreview() throws {
    let first = group("first", [], [text("start", "🧭 First.")])
    let second = group("second", [], [text("end", "Second.")])
    let request = row(0, "request", [markdown("original", [first, second], clickable: true)])
    for caption in ["🧭 First.", "Older revision."] {
        var preview = markdown("preview", [group("visible", [], [text("label", caption), text("more", "…")])])
        preview.classes.insert("chat-request-has-more")
        let copy = row(0, "request", [preview], pinned: true)
        let chat = try #require(panes([session("panel", [request], pinned: copy)]).first)
        let passage = try #require(VSCode.transcript(chat.turns, streaming: false).passages.first)
        #expect(passage.message.text == "🧭 First.\nSecond.")
        #expect(passage.runs.map(\.sourceID) == [caption == "🧭 First." ? "label" : "start", "end"])
        #expect(passage.runs.last?.range.location == 10)
        #expect(chat.pinnedAboveBody == ["original": "clone-0"])
        #expect(chat.clips == ["preview": "clone-0", "original": "row-0"])
    }
}

@Test func vsCodeRetainsAuthoredPunctuationInPinnedOnlyPrompt() throws {
    var preview = markdown("preview", [
        group("visible", [], [text("label", "Wait…"), text("generated", "…")])
    ])
    preview.classes.insert("chat-request-has-more")
    let copy = row(0, "request", [preview], pinned: true)
    let reply = row(1, "response", [markdown("response", [text("value", "Ready.")])])
    let chat = try #require(panes([session("panel", [reply], pinned: copy)]).first)
    let messages = VSCode.transcript(chat.turns, streaming: false).passages.map(\.message.text)
    #expect(messages == ["Wait…", "Ready."])
}

@Test func vsCodeReservesFloatingProgressOnlyWhilePopulatedAndVisible() throws {
    let reply = row(1, "response", [markdown("response", [text("a", "One")])], loading: true)
    let activity = group("spinner", ["chat-working-progress", "progress-container"], [
        markdown("progress-text", [text("status", "Working")])
    ])
    for input in [true, false] {
        for state in ["working", "hidden", "empty"] {
            var chat = session("panel", [prompt(0), reply])
            var slot = group("footer", ["chat-sticky-progress", "interactive-item-container"],
                             state == "empty" ? [] : [activity])
            if state == "hidden" { slot.classes.insert("hidden") }
            if input {
                chat.children[1].children.append(group("panel-footer", ["chat-input-persistent-content"], [slot]))
            } else {
                chat.children[0].children.append(slot)
            }
            let pane = try #require(panes([chat]).first)
            #expect(pane.footer == (state == "working" ? "footer" : nil))
            #expect(pane.streaming)
            #expect(VSCode.transcript(pane.turns, streaming: true).passages.map(\.message.text) == ["Again?", "One"])
        }
    }
}
