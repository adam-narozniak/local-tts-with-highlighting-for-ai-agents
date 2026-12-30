import Foundation
import struct ReaderCore.Reading
import struct ReaderCore.StreamEvidence
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String>, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: classes, children: children)
}

private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func prompt(_ id: String, _ value: String) -> Node {
    let body = group(id + "-text", ["kiro-streaming-text", "user-message-text"], [text(id + "-value", value)])
    return group(id, ["user-message"], [group(id + "-body", ["user-message-body"], [
        body, group(id + "-attachment", [], [text(id + "-filename", "Attachment")])
    ])])
}

private func reply(_ id: String, _ content: [Node]) -> Node {
    group(id, ["agent-message"], [
        group(id + "-meta", ["agent-message-meta"], [text(id + "-speaker", "Kiro")]),
        group(id + "-body", ["kiro-streaming-text", "agent-message-body", "agent-message-markdown"], content)
    ])
}

private func session(_ id: String, _ messages: [Node], action: String = "Send prompt (Enter)") -> Node {
    let history = messages.isEmpty
        ? group(id + "-empty", ["empty-session-title"], [text(id + "-title", "Start a session")])
        : group(id + "-content", ["session-view-content"], messages)
    let draft = Node(id: id + "-draft", role: "AXTextArea", classes: ["chat-input-content"], text: "Draft")
    let send = Node(id: id + "-send", role: "AXButton", classes: ["kiro-button"], text: action)
    let composer = group(id + "-wrapper", ["chat-input-wrapper"], [draft, send])
    return group(id, ["session-view-container"], [
        group(id + "-timeline", ["session-view-timeline"], [history]),
        group(id + "-input", ["session-view-input"], [composer])
    ])
}

private func webview(_ session: Node) -> Node {
    let id = session.id
    let document = group(id + "-root", [], [session])
    let inner = Node(id: id + "-inner", role: "AXWebArea", children: [document])
    let outer = Node(id: id + "-outer", role: "AXWebArea", children: [group(id + "-page", [], [inner])])
    return group(id + "-overlay", ["webview-overlay-content"], [
        group(id + "-frame", ["webview", "ready"], [outer])
    ])
}

private func panes(_ sessions: [Node], signedOut: Bool = false) -> [WebChatPane] {
    var workbench = group("workbench", ["monaco-workbench"], sessions.map(webview))
    if signedOut { workbench.classes.insert("kiro-sign-in-overlay-visible") }
    let web = Node(id: "web", role: "AXWebArea", children: [workbench])
    return Kiro.panes(in: Node(id: "window", role: "AXWindow", children: [web]))
}

@Test func kiroReadsOnlyDirectMessagesAndJoinsInterruptedReplies() throws {
    let tools = group("tools", ["tool-group"], [
        reply("nested", [text("secret", "Subagent output")]),
        session("embedded", [prompt("nested-prompt", "Another conversation")])
    ])
    let thought = group("thought", ["kiro-streaming-text"], [text("thinking", "Thinking")])
    let found = panes([session("main", [
        prompt("q1", "First?"), thought, reply("a", [text("one", "Before.")]), tools,
        reply("b", [text("two", "After.")]), prompt("q2", "Next?"), reply("c", [text("three", "Done.")])
    ])])
    #expect(found.count == 1)
    let pane = try #require(found.first)
    let result = Kiro.transcript(pane.turns, streaming: pane.streaming)
    #expect(result.passages.map(\.message.role) == [.user, .assistant, .user, .assistant])
    #expect(result.passages.map(\.message.text) == ["First?", "Before.\nAfter.", "Next?", "Done."])
    #expect(!result.isStreaming)
}

@Test func kiroMapsUnicodeInlineCodeLinksAndFencesToTheirSources() throws {
    let symbol = Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("x", "x")])
    let link = Node(id: "url", role: "AXLink", children: [text("caption", "docs")])
    let line = group("line", [], [text("start", "🧭 Try "), symbol, text("and", " and "), link, text("end", ".")])
    let fence = group("fence", ["shiki"], [text("code", "print(x)")])
    let pane = try #require(panes([session("main", [reply("a", [line, fence])])]).first)
    let passage = try #require(Kiro.transcript(pane.turns, streaming: false).passages.first)
    #expect(passage.message.text == "🧭 Try x and docs.\nprint(x)")
    #expect(passage.message.codeRanges == [NSRange(location: 19, length: 8)])
    #expect(passage.runs.filter(\.isLink).map(\.range) == [NSRange(location: 13, length: 4)])
    #expect(passage.selected("x and docs")?.runs.map(\.sourceID) == ["x", "and", "caption"])
}

@Test func kiroKeepsEmptyPaneAndStreamingComposerSeparate() throws {
    let active = session("active", [prompt("q", "Why?"), reply("a", [text("value", "Because")])],
                         action: "Steer the running agent (Enter)")
    let found = panes([active, session("empty", [])])
    #expect(found.count == 2)
    let chat = try #require(found.first { $0.container == "active" })
    let empty = try #require(found.first { $0.container == "empty" })
    #expect(chat.viewport != empty.viewport)
    #expect(chat.editors == ["active-draft"])
    #expect(empty.editors == ["empty-draft"])
    #expect(empty.turns.isEmpty && !empty.streaming)
    #expect(Kiro.transcript(chat.turns, streaming: chat.streaming).isStreaming)
}

@Test func kiroIgnoresVoiceControlsAndCoveredSessions() throws {
    #expect(ChatApp(rawValue: "dev.kiro.desktop") == .kiro)
    #expect(ChatApp(rawValue: "dev.kiro.desktop.helper") == nil)
    let chat = session("chat", [reply("a", [text("answer", "Finished.")])], action: "Stop voice input")
    let visible = try #require(panes([chat]).first)
    #expect(!visible.streaming)
    #expect(panes([chat], signedOut: true).isEmpty)
}

@Test func kiroScopesNestedFramesToTheAgentExtension() {
    func accepts(_ value: String) -> Bool { Kiro.isAgentFrame(URL(string: value)) }
    let url = "vscode-webview://sample/index.html?parentId=1&extensionId=kiro.kiroAgent"
    #expect(accepts(url))
    #expect(!accepts(url + ".other"))
    #expect(!accepts(url + "&extensionId=other"))
    #expect(!accepts("https://example.com/index.html?extensionId=kiro.kiroAgent"))
    #expect(!accepts("vscode-webview://sample/index.html?extensionId=another.editor"))
}

@Test(arguments: [0, 11]) func kiroReadsFlattenedParagraphsAcrossTurnBoundaries(scrollbar: CGFloat) throws {
    let code = Node(id: "tokens", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["[counter-reset:line]"],
                    children: [text("token", "print(2)")])
    let rows = [
        group("checkpoint", ["kiro-checkpoint-bar"], [text("restore", "Restore")]),
        group("q", [], [text("q1", "Explain.")]),
        group("speaker", ["agent-message-role"], [text("name", "Kiro")]),
        group("thought", ["agent-thought-content"], [text("hidden", "Thinking")]),
        group("a", [], [text("a1", "Two.")]),
        group("code", ["rounded-xl", "bg-sidebar", "flex-col"], [text("lang", "python"), code]),
        text("amount", "0.01"),
        Node(id: "copy", role: "AXButton", classes: ["kiro-copy-message-trigger"]),
        group("ignore", [], [text("other", "Widget")]),
        group("again", [], [text("q2", "More?")]),
        group("speaker2", ["agent-message-role"], [text("name2", "Kiro")]),
        group("b", [], [text("a2", "Three.")])
    ]
    var chat = session("main", rows)
    chat.children[0].children = rows
    let viewport = CGRect(x: 100, y: 120, width: 450, height: 600)
    let result = Kiro.panes(in: webview(chat)) { id in
        if id == "main-timeline" { return viewport }
        if ["q", "again"].contains(id) { return CGRect(x: 384 - scrollbar, y: 20, width: 150, height: 1) }
        return viewport.insetBy(dx: 8, dy: 8).divided(atDistance: scrollbar, from: .maxXEdge).remainder
    }
    let pane = try #require(result.first)
    let passages = Kiro.transcript(pane.turns, streaming: false).passages
    #expect(passages.map(\.message.text) == ["Explain.", "Two.\nprint(2)", "More?", "Three."])
    #expect(passages.first { $0.message.id == "speaker" }?.message.codeRanges == [NSRange(location: 5, length: 8)])
}

@Test(arguments: [true, false]) func kiroRecognizesZoomedChatWithOrWithoutCheckpoints(checkpoint: Bool) throws {
    let area = CGRect(x: 819, y: 213, width: 649, height: 526)
    var chat = session("main", [])
    var rows = [
        group("q", [], [text("u", "Question")]),
        group("speaker", ["agent-message-role"], [text("title", "Kiro")]),
        group("a", [], [text("answer", "Reply")])
    ]
    if checkpoint { rows.insert(group("bar", ["kiro-checkpoint-bar"], []), at: 0) }
    chat.children[0].children = rows
    let frames = ["main-timeline": area, "bar": CGRect(x: 831, y: 224, width: 614, height: 29),
                  "q": CGRect(x: 904, y: 273, width: 530, height: 141),
                  "speaker": CGRect(x: 891, y: 443, width: 39, height: 28),
                  "a": CGRect(x: 831, y: 535, width: 614, height: 36)]
    let pane = try #require(Kiro.panes(in: webview(chat), frame: { frames[$0] }).first)
    #expect(pane.turns.map(\.role) == [.user, .assistant])
}

@Test func kiroReadsStandaloneQuotationWithParagraphAndStyleBoundaries() throws {
    let quote = group("quote", ["my-4", "border-l-4", "pl-4", "italic"], [
        group("p", [], [text("one", "First paragraph.")]),
        group("next", [], [text("two", "Second "), text("bold", "paragraph.")])
    ])
    var chat = session("main", [])
    chat.children[0].children = [group("speaker", ["agent-message-role"], []), quote]
    let pane = try #require(Kiro.panes(in: webview(chat)) { id in
        if id == "main-timeline" { return CGRect(x: 216, y: 65, width: 527, height: 774) }
        if id == "speaker" { return CGRect(x: 266, y: 147, width: 26, height: 20) }
        return CGRect(x: 224, y: 183, width: 511, height: 39)
    }.first)
    let result = Kiro.transcript(pane.turns, streaming: false)
    #expect(result.passages.map(\.message.text) == ["First paragraph.\nSecond paragraph."])
}

@Test func kiroStopsAtCodeEvenWhenChromiumUnloadsTheFence() throws {
    let empty = Node(id: "fence", role: "AXGroup", subrole: "AXEmptyGroup",
                     classes: ["bg-sidebar", "rounded-xl", "flex-col"])
    let loaded = group("fence", empty.classes, [
        Node(id: "code", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["[counter-reset:line]"],
             children: [text("line", "f()")])
    ])
    func capture(_ fence: Node, after: String) throws -> Passage {
        let reply = Transcript.Blocks(id: "r", role: .assistant, content: [
            text("before", "Before."), fence, text("after", after)
        ])
        return try #require(Kiro.transcript([reply], streaming: true).passages.first)
    }
    for (fence, replacement) in [(empty, loaded), (loaded, empty)] {
        let result = try capture(fence, after: "After.")
        let passage = result.message.passage
        let stopped = Reading([passage], policy: .stop)
        #expect(stopped.stoppedAtCode && stopped.text == "Before.")
        #expect(Reading([passage], policy: .skip).text == "Before.\n\nAfter.")
        #expect(result.runs.last?.sourceID == "after")
        let next = try capture(replacement, after: "After. Another sentence.").message.passage
        var evidence = StreamEvidence()
        #expect(evidence.refresh(from: passage, to: next, policy: .skip) == .matching)
    }
    let codeOnly = Transcript.Blocks(id: "code", role: .assistant, content: [empty])
    let passages = Kiro.transcript([codeOnly], streaming: false).passages.map(\.message.passage)
    #expect(Reading(passages, policy: .stop).stoppedAtCode)
    #expect(Reading(passages, policy: .read).words.isEmpty)
}

@Test func kiroSkipsFlattenedAttachmentsBesidePromptLists() throws {
    let items = [["kiro-document-strip"], ["image-strip"], ["list-disc"]].enumerated().map { index, classes in
        Node(id: "list-\(index)", role: "AXList", classes: Set(classes),
             children: [group("item-\(index)", [], [text("t-\(index)", index == 2 ? "Visible" : "Filename")])])
    }
    var chat = session("main", [])
    chat.children[0].children = items
    let pane = try #require(Kiro.panes(in: webview(chat)) { id in
        id == "main-timeline" ? CGRect(x: 0, y: 0, width: 450, height: 600)
            : CGRect(x: 234, y: 32, width: 200, height: 60)
    }.first)
    #expect(pane.turns.first?.content.map(\.id) == ["list-2"])
    #expect(Kiro.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["Visible"])
}
