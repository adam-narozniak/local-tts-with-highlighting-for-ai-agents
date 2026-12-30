import Foundation
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String>, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: classes, children: children)
}

private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func section(_ token: String, _ index: Int, _ children: [Node]) -> Node {
    Node(id: "\(token)-\(index)", role: "AXGroup", classes: ["markdown-section"], children: children,
         identifier: "markdown-section-123-456-\(token)-\(index)")
}

private func reply(_ token: String, _ body: [Node]) -> Node {
    Node(id: "answer-" + token, role: "AXGroup", classes: ["composer-rendered-message", "relative"],
         children: [group("body-" + token, [], body)], identifier: "bubble-" + token)
}

private func prompt(_ token: String, active: Bool = false) -> Node {
    let input = group("question-" + token, ["aislash-editor-input-readonly"], [
        group("line-" + token, [], [text("request-" + token, "How?")])
    ])
    let message = group("human-" + token, ["composer-human-message"], [input])
    let action = group("button-" + token, ["anysphere-icon-button", active ? "stop-button" : "restore-button"], [])
    return Node(id: "prompt-" + token, role: "AXGroup",
                classes: ["composer-rendered-message", "composer-sticky-human-message"],
                children: [group("wrap-" + token, ["composer-human-message-container"], [message, action])],
                identifier: "bubble-" + token)
}

private func chat(_ id: String, _ rows: [Node]) -> Node {
    let pair = group(id + "-pair", ["composer-human-ai-pair-container"], rows)
    let history = group(id + "-history", ["composer-messages-container"], [pair])
    let input = group(id + "-input", ["full-input-box"], [
        Node(id: id + "-draft", role: "AXTextArea", classes: ["aislash-editor-input"], text: "Draft")
    ])
    return group(id, ["composer-bar", "editor"], [history, input])
}

private func panes(_ nodes: [Node]) -> [WebChatPane] {
    Cursor.panes(in: Node(id: "window", role: "AXWindow", children: [
        Node(id: "web", role: "AXWebArea", children: nodes)
    ]))
}

@Test func cursorPreservesInlineLinksAndCodeLinesInUTF16() throws {
    #expect(ChatApp(rawValue: "com.todesktop.230313mzl4w4u92") == .cursor)
    #expect(ChatApp(rawValue: "com.todesktop.230313mzl4w4u92.helper") == nil)
    let link = group("link", ["markdown-link"], [text("caption", "guide")])
    let line = section("bb1234", 0, [text("first", "🧭 Use "), text("symbol", "x"), text("in", " in "), link])
    let code = group("code", ["composer-code-block-container", "composer-message-codeblock"], [
        group("content", ["composer-code-block-content"], [
            group("one", ["slim-code-line-content"], [text("lhs", "x"), text("rhs", " = 1")]),
            group("two", ["slim-code-line-content"], [text("print", "print(x)")])
        ])
    ])
    let answer = reply("bb1234", [line, section("bb1234", 2, [code])])
    let pane = try #require(panes([chat("main", [prompt("aa1234"), answer])]).first)
    #expect(pane.clips == ["question-aa1234": "human-aa1234"])
    #expect(pane.stickyPrompts == ["prompt-aa1234"])
    #expect(pane.pinnedAbove == ["answer-bb1234": "prompt-aa1234"])
    let transcript = Cursor.transcript(pane.turns, streaming: pane.streaming)
    #expect(transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(transcript.passages.first?.message.text == "How?")
    let result = try #require(transcript.passages.last)
    #expect(result.message.text == "🧭 Use x in guide\nx = 1\nprint(x)")
    #expect(result.runs.filter(\.isLink).map(\.range) == [NSRange(location: 12, length: 5)])
    #expect(result.message.codeRanges == [NSRange(location: 18, length: 14)])
    #expect(result.selected("x in guide")?.runs.map(\.sourceID) == ["symbol", "in", "caption"])
}

@Test func cursorScopesEditorsAndGenerationToTheOwningPane() throws {
    let left = chat("left", [prompt("aa1234", active: true), reply("bb1234", [
        section("bb1234", 0, [text("l", "Still writing")])
    ])])
    let right = chat("right", [prompt("aa5678"), reply("bb5678", [
        section("bb5678", 0, [text("r", "Finished.")])
    ])])
    let found = panes([left, right])
    #expect(found.count == 2)
    let first = try #require(found.first { $0.viewport == "left-history" })
    let second = try #require(found.first { $0.viewport == "right-history" })
    #expect(first.editors == ["left-draft"] && second.editors == ["right-draft"])
    let active = Cursor.transcript(first.turns, streaming: first.streaming)
    let idle = Cursor.transcript(second.turns, streaming: second.streaming)
    #expect(active.isStreaming && !idle.isStreaming)
    #expect(active.passages.map(\.message.text) == ["How?", "Still writing"])
    #expect(idle.passages.map(\.message.text) == ["How?", "Finished."])
}

@Test func cursorReadsDetachedTableWithGroupedHeaderOnlyOnce() throws {
    let header = Node(id: "h", role: "AXCell", children: [text("name", "Order")])
    let value = Node(id: "v", role: "AXCell", children: [text("value", "First")])
    let table = Node(id: "table", role: "AXTable", classes: ["markdown-table"], children: [
        group("head", [], [Node(id: "labels", role: "AXRow", children: [header])]),
        Node(id: "row", role: "AXRow", children: [value]),
        Node(id: "column", role: "AXColumn", children: [header, value]),
        group("duplicate", [], [header])
    ], columnHeaders: ["h"])
    let answer = reply("bb1234", [section("bb1234", 0, [text("intro", "Start")]), table,
                                  section("bb1234", 4, [text("end", "End")])])
    let pane = try #require(panes([chat("main", [answer])]).first)
    let result = try #require(Cursor.transcript(pane.turns, streaming: false).passages.first)
    #expect(result.message.text == "Start\nOrder\nFirst\nEnd")
    #expect(result.message.tables.count == 1)
}

@Test func cursorRejectsToolsPreviewsAndUnrelatedMarkdown() throws {
    let tool = group("tool", ["composer-tool-former-message"], [
        prompt("aa1234", active: true), section("bb1234", 0, [text("log", "Output")])
    ])
    let preview = group("preview", ["composer-messages-container"], [
        reply("cc1234", [section("cc1234", 0, [text("task", "Subagent")])])
    ])
    let embedded = Node(id: "embedded", role: "AXWebArea", children: [chat("other", [prompt("aa5678")])])
    let answer = reply("bb1234", [
        tool, group("think", ["markdown-think"], [section("bb1234", 1, [text("thought", "Thinking")])]), preview,
        Node(id: "toolbar", role: "AXToolbar", children: [section("bb1234", 2, [text("action", "Copy")])]),
        section("bb5678", 1, [text("unrelated", "Wrong message")]),
        section("bb1234", 3, [text("answer", "Done.")])
    ])
    let found = panes([embedded, section("cc5678", 0, [text("file", "File")]), chat("main", [answer])])
    #expect(found.count == 1)
    let pane = try #require(found.first)
    #expect(!pane.streaming)
    #expect(Cursor.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["Done."])
}

@Test func cursorSuppressesHistoryBehindWelcomeScreen() {
    let welcome = group("sign-in", ["onboarding-v2-welcome-button"], [text("label", "Log In")])
    #expect(panes([chat("main", [prompt("aa1234")]), welcome]).isEmpty)
}

@Test func cursorLeavesEditingAndCitationsToTheHost() throws {
    let line = section("bb1234", 0, [
        text("intro", "See "), group("citation", ["markdown-citation-link"], [text("caption", "[1]")])
    ])
    let pane = try #require(panes([chat("main", [prompt("aa1234"), reply("bb1234", [line])])]).first)
    let result = Cursor.transcript(pane.turns, streaming: false)
    #expect(result.passages.map(\.message.text) == ["How?", "See [1]"])
    #expect(result.passages.flatMap(\.runs).filter(\.isLink).map(\.sourceID) == ["request-aa1234", "caption"])
}

@Test func cursorEmptySplitRetainsFocusAndQuickChatOccludesTheEditor() throws {
    let old = chat("old", [prompt("aa1234")])
    let input = Node(id: "draft", role: "AXTextArea", classes: ["aislash-editor-input"])
    let empty = group("new", ["composer-bar", "editor", "empty"], [input])
    let result = panes([old, empty])
    #expect(result.count == 2)
    let newChat = try #require(result.first { $0.container == "new" })
    #expect(newChat.turns.isEmpty && newChat.editors == ["draft"])
    let floating = group("float", ["quick-agent-conversation"], [chat("preview", [prompt("aa2345")])])
    #expect(panes([old, floating]).isEmpty)
}

@Test func cursorScopesStopIconsToSendControlWithoutAPrompt() throws {
    let stop = group("stop", ["anysphere-icon-button"], [group("icon", ["codicon-debug-stop"], [])])
    var pane = chat("chat", [reply("bb1234", [section("bb1234", 0, [text("part", "Growing")])])])
    pane.children.append(group("voice", ["voice-input"], [stop]))
    #expect(panes([pane]).first?.streaming == false)
    pane.children.append(group("send", ["send-with-mode"], [stop]))
    #expect(panes([pane]).first?.streaming == true)
    pane.children.removeLast()
    pane.children.append(Node(id: "send", role: "AXGroup", classes: ["send-with-mode"], text: "\u{ead7}"))
    let result = try #require(panes([pane]).first)
    #expect(Cursor.transcript(result.turns, streaming: result.streaming).isStreaming)
}

@Test func cursorLeavesLinkedCodeInlineAndClipsPartialReplyLines() throws {
    let line = section("bb1234", 0, [
        text("intro", "Read "), group("link", ["markdown-inline-code"], [text("name", "File.swift")]),
        text("period", "."), group("toolbar", ["markdown-section-toolbar"], [text("copy", "Copy")])
    ])
    let pane = try #require(panes([chat("main", [reply("bb1234", [line])])]).first)
    let result = try #require(Cursor.transcript(pane.turns, streaming: false).passages.first)
    #expect(result.message.text == "Read File.swift.")
    #expect(result.runs.filter(\.isLink).map(\.sourceID) == ["name"])
    let pinned = CGRect(x: 607, y: -810, width: 319, height: 34)
    let glyph = CGRect(x: 627, y: -782, width: 50, height: 17)
    #expect(WebChatPane.clip(glyph, below: pinned) == CGRect(x: 627, y: -776, width: 50, height: 11))
}

@Test func cursorPinnedPromptStillCoversTheReplyDuringEditing() throws {
    var editing = prompt("aa1234")
    editing.children = [Node(id: "input", role: "AXTextArea", classes: ["aislash-editor-input"], text: "Draft")]
    let first = reply("bb1234", [section("bb1234", 0, [text("part", "First")])])
    let second = reply("cc1234", [section("cc1234", 0, [text("end", "Second")])])
    let pane = try #require(panes([chat("main", [editing, first, second])]).first)
    #expect(pane.pinnedAbove == [first.id: editing.id, second.id: editing.id])
    #expect(pane.stickyPrompts == [editing.id])
    #expect(Cursor.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["First", "Second"])
}
