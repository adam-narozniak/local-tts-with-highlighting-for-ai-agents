import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess

// Sanitized shape of the Antigravity 2.42 conversation. Unlike ChatGPT,
// Markdown paragraphs are unadorned groups, with styling on their children.
private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func heading(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXHeading", classes: ["sr-only", "select-none", "m-0"], text: value,
         children: [text(id + "-label", value)])
}

private func paragraph(_ id: String, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", children: children)
}

private func viewport(_ blocks: [Node]) -> Node {
    Node(id: "region", role: "AXGroup", classes: ["md-table-bleed", "overflow-y-auto"], children: [
        paragraph("column", [Node(id: "stack", role: "AXGroup", classes: ["gap-y-3"], children: blocks)])
    ])
}

private let prompt: [Node] = [
    heading("title", "Conversation"), heading("u", "You said"),
    paragraph("outside", [Node(id: "bubble", role: "AXGroup", classes: ["agy-user-bubble"], children: [
        Node(id: "input", role: "AXGroup", classes: ["whitespace-pre-wrap"], children: [
            text("question", "Plan a hike.")
        ])
    ])]),
    text("time", "12:00"), Node(id: "edit", role: "AXButton", text: "Edit")
]

private func sideViewport(_ blocks: [Node]) -> Node {
    var side = viewport(blocks)
    side.classes = ["h-full", "overflow-y-auto", "overscroll-y-none", "isolate", "w-full", "px-4"]
    return side
}

@Test func antigravitySideChatNeedsItsOwnComposerAndSpeakerHeadings() throws {
    let main = Node(id: "main", role: "AXGroup", classes: ["group/pane"])
    let region = Node(id: "tab", role: "AXGroup", subrole: "AXLandmarkRegion")
    let primary = try #require(Antigravity.Column(container: main))
    let side = try #require(Antigravity.Column(container: region))
    #expect(primary != side)
    #expect(Antigravity.Column(viewport: viewport(prompt)) == primary)
    #expect(Antigravity.Column(viewport: sideViewport(prompt)) == side)
    #expect(primary.pane(viewportID: "a", hasComposer: true, hasPrimary: false) == .main)
    #expect(side.pane(viewportID: "b", hasComposer: true, hasPrimary: true) == .side("b"))
    #expect(side.pane(viewportID: "b", hasComposer: true, hasPrimary: false) == .side("b"))
    #expect(side.pane(viewportID: "file", hasComposer: false, hasPrimary: true) == nil)
    let file = sideViewport([heading("title", "Document"), paragraph("body", [text("p", "Contents")])])
    #expect(Antigravity.transcript(in: file, streaming: true).passages.isEmpty)
    let scroll = Node(id: "other", role: "AXGroup", classes: ["overflow-y-auto", "px-4"])
    #expect(Antigravity.Column(viewport: scroll) == nil)
    #expect(Antigravity.Column(container: scroll) == nil)
}

@Test func antigravitySidePromptReadsInlineCaptionWithoutTakingItsClick() throws {
    let header = Node(id: "context", role: "AXButton", classes: ["agy-user-bubble-header"],
                      children: [text("hidden", "Context")])
    let link = Node(id: "link", role: "AXButton", classes: ["inline-pill", "text-link"],
                    text: "Hidden destination", children: [
        Node(id: "icon", role: "AXImage"), text("caption", "🌲 Route")
    ])
    let input = Node(id: "input", role: "AXGroup", classes: ["whitespace-pre-wrap", "select-text"],
                     children: [link, text("request", " Plan a hike.")])
    let bubble = Node(id: "bubble", role: "AXGroup", classes: ["agy-user-bubble"], children: [header, input])
    let side = sideViewport([
        heading("title", "Side chat"), heading("s1", "You said"), bubble, text("clock", "12:30"),
        heading("s2", "Agent said"), paragraph("p", [text("response", "Take the trail.")])
    ])
    let read = Antigravity.transcript(in: side, streaming: true)
    #expect(read.isStreaming)
    #expect(read.passages.map(\.message.id) == ["s1", "s2"])
    #expect(read.passages.map(\.message.text) == ["🌲 Route Plan a hike.", "Take the trail."])
    let question = try #require(read.passages.first)
    #expect(question.runs.map(\.sourceID) == ["caption", "request"])
    #expect(question.runs.map(\.isLink) == [true, false])
    let word = (question.message.text as NSString).range(of: "Plan")
    #expect(question.runs.last?.localRange(for: word) == NSRange(location: 1, length: 4))
    #expect(question.selected("Plan a hike.")?.runs.first?.sourceID == "request")
}

@Test func antigravitySplitViewAssignsRoundedDividerToSideGutter() {
    let main = CGRect(x: 257, y: 73, width: 616, height: 721)
    let side = CGRect(x: 872, y: 113, width: 632, height: 681)
    let clipped = Antigravity.clip(main, before: side)
    #expect(clipped == CGRect(x: 257, y: 73, width: 615, height: 721))
    #expect(!clipped.intersects(side))
    #expect(Antigravity.clip(main, before: side.offsetBy(dx: 4, dy: 0)) == main)
    #expect(Antigravity.clip(main, before: side.offsetBy(dx: 0, dy: 800)) == main)
    #expect(Antigravity.clip(side, before: main) == side)
}

@Test func antigravityTurnBoundariesStylesSelectionsAndLists() throws {
    let list = Node(id: "list", role: "AXList", children: [
        paragraph("item", [
            Node(id: "number", role: "AXListMarker", text: "1. "),
            Node(id: "bold", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [text("a", "Pack")]),
            text("b", " water.")
        ])
    ])
    let root = viewport(prompt + [
        heading("agent", "Agent said"),
        paragraph("tool", [Node(id: "toggle", role: "AXButton", text: "Details")]),
        paragraph("line", [text("start", "Use "),
            Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["whitespace-pre-wrap"],
                 children: [text("label", "map")]), text("end", " 🎒 here.")]),
        Node(id: "h", role: "AXHeading", text: "You said", children: [text("visible", "You said")]), list,
        Node(id: "embed", role: "AXGroup", classes: ["group/embed"], children: [text("secret", "Widget")]),
        Node(id: "meta", role: "AXGroup", subrole: "AXFieldset", children: [text("time2", "12:11")]),
        heading("agent2", "Agent said"), paragraph("p2", [text("last", "Done.")])
    ])
    let read = Antigravity.transcript(in: root, streaming: false)
    #expect(read.passages.map(\.message.role) == [.user, .assistant, .assistant])
    #expect(read.passages.map(\.message.id) == ["u", "agent", "agent2"])
    #expect(read.passages.map(\.message.text) == ["Plan a hike.", "Use map 🎒 here.\nYou said\nPack water.", "Done."])
    let answer = try #require(read.passages.first(where: { $0.message.id == "agent" }))
    #expect(answer.message.codeRanges.isEmpty)
    #expect(answer.runs.last?.previousID == "a")
    let selection = try #require(answer.selected("1. Pack water."))
    #expect(selection.message.text == "Pack water.")
    #expect(selection.runs.map(\.sourceID) == ["a", "b"])
    let word = (answer.message.text as NSString).range(of: "water")
    #expect(answer.runs.last?.localRange(for: word) == NSRange(location: 1, length: 5))
}

@Test func antigravityScopeRejectsNonChatContent() {
    let fake = [heading("spoof", "Agent said"), paragraph("body", [text("x", "Hidden")])]
    let shell = Node(id: "shell", role: "AXGroup", classes: ["overflow-y-auto"], children: fake)
    #expect(Antigravity.transcript(in: shell, streaming: false).passages.isEmpty)
    let unrelated = [
        Node(id: "browser", role: "AXWebArea", children: fake),
        Node(id: "nav", role: "AXGroup", subrole: "AXLandmarkNavigation", children: fake),
        Node(id: "draft", role: "AXTextArea", children: fake),
        Node(id: "footer", role: "AXGroup", classes: ["surface-composer"], children: fake),
        Node(id: "math", role: "AXGroup", subrole: "AXDocumentMath", children: fake)
    ]
    #expect(unrelated.allSatisfy(Antigravity.excluded))
    #expect(Antigravity.transcript(in: viewport(unrelated), streaming: true).passages.isEmpty)
    let chat = viewport(prompt + [heading("reply", "Agent said"), text("clock", "Yesterday")])
    #expect(!Antigravity.transcript(in: chat, streaming: true).isStreaming)
    #expect(Antigravity.transcript(in: chat, streaming: false).passages.count == 1)
}

@Test func antigravityCodeTablesAndStreaming() throws {
    let header = Node(id: "head", role: "AXCell", children: [text("city", "City")])
    let value = Node(id: "value", role: "AXCell", children: [text("name", "Oslo")])
    let table = Node(id: "table", role: "AXTable", children: [
        Node(id: "r1", role: "AXRow", children: [header]),
        Node(id: "r2", role: "AXRow", children: [value]),
        Node(id: "duplicate", role: "AXColumn", children: [header, value])
    ], columnHeaders: ["head"])
    let chat = viewport([
        heading("reply", "Agent said"), paragraph("intro", [text("intro1", "Before.")]),
        Node(id: "code", role: "AXGroup", classes: ["md-code-block"], children: [text("src", "let x = 1")]),
        paragraph("more", [text("more1", "After.")]),
        Node(id: "host", role: "AXGroup", classes: ["md-table-host"], children: [table])
    ])
    let result = Antigravity.transcript(in: chat, streaming: Antigravity.isStopButton("Stop generating (Esc)"))
    #expect(result.isStreaming)
    #expect(!Antigravity.isStopButton("Send message"))
    let message = try #require(result.passages.first?.message)
    #expect(message.tables.count == 1)
    #expect(message.text == "Before.\nlet x = 1\nAfter.\nCity\nOslo")
    let reading = Reading([.init(id: message.id, text: message.text, code: message.codeRanges, tables: message.tables)],
                          policy: .skip)
    #expect(reading.text == "Before.\n\nAfter.\nCity\nOslo")
    #expect(reading.source(for: (reading.text as NSString).range(of: "After"))?.range ==
            (message.text as NSString).range(of: "After"))
}

@Test func menuTargetsOnlyThePreviousOrSoleRunningChat() {
    let a = ChatTarget(app: .chatGPT, pid: 7)
    let b = ChatTarget(app: .antigravity, pid: 9)
    #expect(ChatTarget.backgroundTarget(previous: nil, running: [b]) == b)
    #expect(ChatTarget.backgroundTarget(previous: nil, running: [a, b]) == nil)
    #expect(ChatTarget.backgroundTarget(previous: b, running: [a, b]) == b)
    #expect(ChatTarget.backgroundTarget(previous: b, running: [a]) == nil)
    #expect(ChatTarget.backgroundTarget(previous: b, running: [.init(app: .chatGPT, pid: 9)]) == nil)
}
