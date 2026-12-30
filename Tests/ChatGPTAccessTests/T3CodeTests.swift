import Foundation
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String>, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: classes, children: children)
}

private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func author(_ id: String, _ name: String) -> Node {
    Node(id: id, role: "AXHeading", classes: ["sr-only", "select-none"], text: name)
}

private func timestamp(_ id: String) -> Node {
    group(id, ["text-muted-foreground", "text-xs", "tabular-nums"], [text(id + "-time", "12:30")])
}

private func reply(_ id: String, _ content: [Node]) -> Node {
    group(id, ["relative", "min-w-0", "px-1", "py-0.5"], [
        author(id + "-author", "T3 Code"),
        group(id + "-body", [], [group(id + "-prose", ["outline-none"], content)]),
        Node(id: id + "-copy", role: "AXButton", text: "Copy message"), timestamp(id + "-stamp")
    ])
}

private func session(_ id: String, _ rows: [Node], button: String = "Submit message") -> Node {
    let timeline = group(id + "-timeline", ["messages-timeline-scroll", "scrollbar-gutter-both", "h-full",
        "min-h-0", "overflow-x-hidden", "overscroll-y-contain", "[overflow-anchor:none]"],
        [group(id + "-rows", [], rows)])
    let region = Node(id: id + "-chat", role: "AXGroup", subrole: "AXLandmarkRegion",
                      classes: ["relative", "flex", "min-h-0", "flex-1", "flex-col", "bg-background"],
                      children: [group(id + "-wrap", ["relative", "h-full", "min-h-0", "@container-size"], [timeline])])
    let stack = group(id + "-stack", ["group/composer-stack", "pointer-events-auto", "relative", "z-10",
        "mx-auto", "w-full", "max-w-(--chat-content-max-width)"], [
        Node(id: id + "-draft", role: "AXTextArea", classes: ["composer-tiptap"], text: "Unsent draft"),
        Node(id: id + "-action", role: "AXButton", text: button)
    ])
    let overlay = group(id + "-overlay", ["pointer-events-none", "absolute", "inset-x-0", "bottom-0",
        "z-20", "pt-1.5", "sm:pt-2"], [stack])
    return group(id, ["relative", "flex", "min-h-0", "min-w-0", "flex-1", "flex-col"], [region, overlay])
}

private func panes(_ nodes: [Node]) -> [WebChatPane] {
    T3Code.panes(in: Node(id: "window", role: "AXWindow", children: [
        Node(id: "web", role: "AXWebArea", children: nodes)
    ]))
}

@Test func t3CodePreservesInlineAndFencedTextInUTF16() throws {
    #expect(ChatApp(rawValue: "com.t3tools.t3code") == .t3Code)
    #expect(ChatApp(rawValue: "com.t3tools.t3code.helper") == nil)
    let prompt = group("question", ["relative", "min-w-0", "max-w-[80%]", "rounded-2xl", "text-message-foreground"], [
        author("you", "You"), group("prompt", ["relative"], [group("p", [], [text("q", "How?")])])
    ])
    let inline = Node(id: "x", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("symbol", "x")])
    let link = Node(id: "url", role: "AXLink", children: [text("caption", "guide")])
    let line = group("line", [], [text("intro", "🧭 Use "), inline, text("space", " in "), link, text("dot", ".")])
    let header = group("header", ["chat-markdown-codeblock-header", "select-none"], [
        text("language", "Python"), Node(id: "actions", role: "AXToolbar", children: [text("copy", "Copy code")])
    ])
    let block = Node(id: "code", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("example", "print(x)")])
    let answer = reply("answer", [line, header, group("fence", ["diffs"], [block])])
    let pane = try #require(panes([session("main", [group("row", [], [prompt, timestamp("time")]), answer])]).first)
    let transcript = T3Code.transcript(pane.turns, streaming: pane.streaming)
    #expect(transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(transcript.passages.first?.message.text == "How?")
    let result = try #require(transcript.passages.last)
    #expect(result.message.text == "🧭 Use x in guide.\nprint(x)")
    #expect(result.message.codeRanges == [NSRange(location: 19, length: 8)])
    #expect(result.runs.filter(\.isLink).map(\.range) == [NSRange(location: 12, length: 5)])
    #expect(result.selected("x in guide")?.runs.map(\.sourceID) == ["symbol", "space", "caption"])
}

@Test func t3CodeKeepsSplitGenerationAndDraftsLocal() throws {
    let left = session("left", [reply("a", [group("one", [], [text("l", "Still writing")])])], button: "Stop generation")
    let right = session("right", [reply("b", [group("two", [], [text("r", "Finished.")])])])
    let found = panes([left, right])
    #expect(found.count == 2)
    let first = try #require(found.first { $0.viewport == "left-timeline" })
    let second = try #require(found.first { $0.viewport == "right-timeline" })
    #expect(first.editors == ["left-draft"] && second.editors == ["right-draft"])
    let active = T3Code.transcript(first.turns, streaming: first.streaming)
    let idle = T3Code.transcript(second.turns, streaming: second.streaming)
    #expect(active.isStreaming && !idle.isStreaming)
    #expect(active.passages.map(\.message.text) == ["Still writing"])
    #expect(idle.passages.map(\.message.text) == ["Finished."])
}

@Test func t3CodeRejectsUnrelatedMarkdownAndEmbeddedTimelines() throws {
    let preview = reply("preview", [group("paragraph", [], [text("sample", "Preview")])])
    let embedded = Node(id: "embedded", role: "AXWebArea", children: [session("external", [preview])])
    let tool = group("tool", ["relative", "min-w-0", "px-1", "py-0.5"], [
        author("label", "Activity"), group("output", ["chat-markdown"], [text("log", "Output")])
    ])
    let found = panes([preview, embedded, session("main", [tool, timestamp("time")])])
    #expect(found.flatMap(\.turns).isEmpty)
    #expect(!found.contains { $0.viewport == "external-timeline" })
}

@Test func t3CodeClipsCodeUnderThePinnedHeader() {
    let header = CGRect(x: 44, y: 80, width: 360, height: 32)
    let line = CGRect(x: 56, y: 90, width: 70, height: 18)
    #expect(WebChatPane.clip(line, below: header) == nil)
    #expect(WebChatPane.clip(line.offsetBy(dx: 0, dy: 12), below: header) == CGRect(x: 56, y: 112, width: 70, height: 8))
    #expect(WebChatPane.clip(line, below: header.offsetBy(dx: 0, dy: -45)) == line)
}

@Test func t3CodeEditingQueuedPromptKeepsStreamingLocal() throws {
    let body = reply("a", [text("part", "Pending")])
    for button in ["Queue message", "Update queued message", "Updating queued message", "Steer message"] {
        let active = try #require(panes([session("main", [body], button: button)]).first)
        #expect(T3Code.transcript(active.turns, streaming: active.streaming).isStreaming)
    }
    let idle = try #require(panes([session("main", [body])]).first)
    #expect(!T3Code.transcript(idle.turns, streaming: idle.streaming).isStreaming)
}

@Test func t3CodePreservesNestedPromptScrollBounds() throws {
    let body = group("body", ["relative"], [group("p", [], [text("prompt", "A long request.")])])
    let scroll = group("scroll", ["px-3", "pb-3", "max-h-96", "overflow-auto"], [group("wrapper", [], [body])])
    let bubble = group("bubble", ["relative", "min-w-0", "max-w-[80%]", "rounded-2xl", "text-message-foreground"], [
        author("sender", "Agent"), group("fold", ["overflow-hidden", "rounded-b-2xl"], [scroll])
    ])
    let pane = try #require(panes([session("main", [bubble, reply("a", [text("r", "OK.")])])]).first)
    #expect(pane.clips == ["body": "scroll"])
    #expect(T3Code.transcript(pane.turns, streaming: false).passages.map(\.message.text) == ["A long request.", "OK."])
}

@Test func t3CodeOrdersRecycledRowsWithTiedFrames() {
    let rows = ["latest", "first", "earlier", "lastPrompt"].map {
        Transcript.Blocks(id: $0, role: $0 == "first" || $0 == "lastPrompt" ? .user : .assistant,
                          content: [group($0 + "-body", [], [text($0 + "-leaf", "Text")])])
    }
    let frames: [String: CGFloat] = ["first": 89, "earlier": 89, "lastPrompt": 816, "latest": 816]
    let glyphs: [String: CGFloat] = ["first-leaf": -582, "earlier-leaf": -120, "lastPrompt-leaf": 981, "latest-leaf": 1056]
    let turns = T3Code.ordered(rows, rowTop: { frames[$0] }, textTop: { glyphs[$0] })
    #expect(turns.map(\.id) == ["first", "earlier", "lastPrompt", "latest"])
    #expect(T3Code.transcript(turns, streaming: true).isStreaming)
}

@Test func t3CodeLocalDraftDoesNotInterruptGrowingReply() throws {
    let first = ChatMessage(id: "response", role: .assistant, text: "One")
    let next = ChatMessage(id: "response", role: .assistant, text: "One more")
    let different = ChatMessage(id: "other", role: .assistant, text: "One more")
    var stream = T3Code.Stream()
    func update(latest: ChatMessage, previous: ChatMessage?, active: Bool, completed: Bool, now: TimeInterval) -> Bool {
        stream.update(latest: latest, previous: previous, active: active, completed: completed, now: now)
    }
    #expect(update(latest: first, previous: nil, active: true, completed: false, now: 0))
    #expect(update(latest: first, previous: first, active: false, completed: false, now: 1))
    #expect(update(latest: next, previous: first, active: false, completed: false, now: 2))
    #expect(update(latest: next, previous: next, active: false, completed: false, now: 4))
    #expect(!update(latest: different, previous: next, active: false, completed: false, now: 4))
    #expect(!update(latest: next, previous: next, active: false, completed: false, now: 6))
    let final = try #require(panes([session("main", [reply("response", [text("s", "One more")])])]).first)
    #expect(final.completedReplies.contains(next.id))
    #expect(!update(latest: next, previous: first, active: true, completed: true, now: 7))
}
