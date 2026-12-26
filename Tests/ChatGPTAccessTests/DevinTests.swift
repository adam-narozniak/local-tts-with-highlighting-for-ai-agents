import Foundation
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String>, _ children: [Node]) -> Node {
    Node(id: id, role: "AXGroup", classes: classes, children: children)
}

private func text(_ id: String, _ value: String) -> Node {
    Node(id: id, role: "AXStaticText", text: value)
}

private func message(_ id: String, _ label: String, _ blocks: [Node]) -> Node {
    var classes: Set<String> = ["group/message-wrapper", "group/actions-host", "relative", "flex", "flex-col", "gap-1"]
    if label == "User message" { classes.formUnion(["pt-0.5", "mr-0", "ml-auto"]) }
    let prose = group(id + "-prose", ["prose-main", "prose-ds", "prose-ds-dense-v3"], blocks)
    let content = label == "User message"
        ? group(id + "-fold", ["group/collapsible", "relative", "overflow-hidden"], [prose]) : prose
    let body = group(id + "-body", ["relative", "min-w-0", "flex-1", "[overflow-wrap:anywhere]",
                                    "chat-default-tall-lines:leading-[22px]", "text-14", "w-full"], [content])
    return Node(id: id, role: "AXGroup", subrole: "AXApplicationGroup", classes: classes, text: label,
                children: [text(id + "-time", "12:00"), group(id + "-actions", ["transcript-actions-anchor"], [body])])
}

private func session(_ id: String, _ rows: [Node], button: String = "Send") -> Node {
    let history = group(id + "-history", ["message-history", "@container/chat-history-container",
        "relative", "mx-auto", "w-full", "grow", "flex-col", "gap-0"], rows)
    let scroll = group(id + "-scroll", ["h-full", "max-w-full", "overflow-x-hidden", "overscroll-y-contain",
        "[contain:layout_size]", "[overflow-anchor:none]", "scroll-pt-[var(--chat-header-clearance,0px)]"],
        [group(id + "-column", ["@container/chat-pane", "flex", "min-h-full", "flex-col"], [history])])
    let composer = group(id + "-composer", ["group/ticket-drop", "absolute", "bottom-0", "z-30"], [
        Node(id: id + "-draft", role: "AXTextArea", text: "Draft"),
        Node(id: id + "-button", role: "AXButton", text: button)
    ])
    return group(id, ["relative", "flex", "min-h-0", "flex-1", "flex-col", "@container"], [
        group(id + "-root", ["relative", "max-w-full", "flex-1"], [scroll]), composer
    ])
}

private func panes(_ nodes: [Node]) -> [WebChatPane] {
    Devin.panes(in: Node(id: "window", role: "AXWindow", children: [
        Node(id: "workbench", role: "AXWebArea", children: nodes)
    ]))
}

@Test func devinReadsMarkdownWithOriginalUTF16Coordinates() throws {
    #expect(ChatApp(rawValue: "com.exafunction.windsurf") == .devin)
    #expect(ChatApp(rawValue: "com.exafunction.windsurf.helper") == nil)
    let prompt = message("prompt", "User message", [text("question", "Any examples?")])
    let link = Node(id: "link", role: "AXLink", children: [text("caption", "guide")])
    let line = group("paragraph", [], [text("first", "🧩 See "), group("bold", [], [text("second", "the ")]), link])
    let code = Node(id: "fence", role: "AXGroup", subrole: "AXCodeStyleGroup",
                    children: [text("code", "let x = 1\nprint(x)")])
    let reply = message("reply", "Devin message", [line, group("pre", ["sm-skip-fade"], [code])])
    let pane = try #require(panes([session("main", [prompt, reply], button: "Stop Devin")]).first)
    #expect(pane.clips == ["prompt-prose": "prompt-fold"])
    let transcript = Devin.transcript(pane.turns, streaming: pane.streaming)
    #expect(transcript.passages.map(\.message.role) == [.user, .assistant])
    #expect(transcript.passages.first?.message.text == "Any examples?")
    #expect(transcript.isStreaming)
    let answer = try #require(transcript.passages.last)
    #expect(answer.message.text == "🧩 See the guide\nlet x = 1\nprint(x)")
    #expect(answer.runs.filter(\.isLink).map(\.range) == [NSRange(location: 11, length: 5)])
    #expect(answer.message.codeRanges == [NSRange(location: 17, length: 18)])
    #expect(answer.selected("the guide")?.runs.map(\.sourceID) == ["second", "caption"])
}

@Test func devinScopesEachComposerToItsOwnVisibleHistory() throws {
    let reply = message("answer", "Devin message", [text("response", "Done.")])
    let left = group("header", ["[--chat-header-clearance:56px]"], [session("left", [reply], button: "Stop session")])
    let right = session("right", [], button: "Stop Devin")
    let hidden = group("standby", ["[content-visibility:hidden]"], [session("old", [reply])])
    let found = panes([left, hidden, right])
    #expect(found.count == 2)
    let main = try #require(found.first { $0.viewport == "left-scroll" })
    let side = try #require(found.first { $0.viewport == "right-scroll" })
    #expect(main.column == "left-history" && main.footer == "left-composer")
    #expect(side.column == "right-history" && side.footer == "right-composer")
    #expect(main.topInset == 56 && side.topInset == 0)
    #expect(main.editors == ["left-draft"] && side.editors == ["right-draft"])
    #expect(main.turns.count == 1 && !main.streaming)
    #expect(side.turns.isEmpty && side.streaming)
    #expect(!Devin.transcript(side.turns, streaming: side.streaming).isStreaming)
}

@Test func devinRejectsMarkdownOutsideLabeledChatMessages() throws {
    let preview = group("preview", ["prose-main", "prose-ds"], [text("preview-text", "Preview")])
    let tool = group("tool", ["group/tool-call"], [preview])
    let unknown = message("status", "Activity", [text("progress", "Progress")])
    let draft = Node(id: "edit", role: "AXTextArea", children: [message("editing", "User message", [preview])])
    let prompt = message("prompt", "User message", [text("question", "Where?")])
    let fake = group("file", ["message-history"], [prompt])
    let embedded = Node(id: "embedded", role: "AXWebArea", children: [session("unrelated", [prompt])])
    #expect(panes([fake, preview, embedded]).isEmpty)
    let pane = try #require(panes([session("main", [prompt, tool, unknown, draft, preview])]).first)
    let transcript = Devin.transcript(pane.turns, streaming: true)
    #expect(transcript.passages.map(\.message.text) == ["Where?"])
    #expect(!transcript.isStreaming)
}

@Test func devinFlattensBubbleWrappersWithoutLosingCodeLines() throws {
    let inline = Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("i", "x")])
    let line = group("intro", [], [text("a", "Read "), inline, text("b", ".")])
    let single = Node(id: "single", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["block"],
                      children: [text("one", "let x = 1")])
    let code = Node(id: "code", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["block"], children: [
        group("l1", ["shiki-colors", "pl-5"], [text("two", "x += 2")]),
        group("l2", ["shiki-colors", "pl-5"], [text("three", "print(x)")])
    ])
    var row = message("a", "Devin message", [])
    row.children[1].children[0].children = [line, group("container", [], [single, code])]
    let pane = try #require(panes([session("main", [row])]).first)
    let reply = try #require(Devin.transcript(pane.turns, streaming: false).passages.first?.message)
    #expect(reply.text == "Read x.\nlet x = 1\nx += 2\nprint(x)")
    #expect(reply.codeRanges.map { (reply.text as NSString).substring(with: $0) } == ["let x = 1", "x += 2\nprint(x)"])
}

@Test func devinRetainsInlineStylesWhenTheParagraphIsFlattened() throws {
    let inline = Node(id: "inline", role: "AXGroup", subrole: "AXCodeStyleGroup", children: [text("i", "x")])
    let strong = Node(id: "bold", role: "AXGroup", subrole: "AXStrongStyleGroup", children: [text("b", "twice")])
    let row = message("a", "Devin message", [
        text("a", "Repeat "), inline, text("space", " "), strong, text("p", ".")
    ])
    let pane = try #require(panes([session("main", [row])]).first)
    let answer = try #require(Devin.transcript(pane.turns, streaming: false).passages.first?.message)
    #expect(answer.text == "Repeat x twice.")
    #expect(answer.codeRanges.isEmpty)
}

@Test(arguments: ["User message", "Devin message"], ["prose", "wide", "direct"])
func devinIncludesTableBetweenBubbleSegments(label: String, layout: String) throws {
    let table = Node(id: "table", role: "AXTable", children: [
        Node(id: "r", role: "AXRow", children: [
            Node(id: "c", role: "AXCell", children: [text("cell", "Result")])
        ])
    ])
    let prose = group("table-prose", ["prose-main", "prose-ds"], [table])
    var row = message("u", label, [text("before", "Compare")])
    let after = message("after", label, [text("end", "Please.")])
    let wide = group("wide", ["min-w-0"], [layout == "prose" ? prose : table])
    let pieces = [row.children[1], layout == "direct" ? table : wide, after.children[1]]
    let split = group("split", ["flex", "min-w-0", "flex-col", "gap-1"], pieces)
    let content = layout == "direct" ? pieces : [split]
    if label == "User message" {
        row.children = [group("preview", ["min-w-0"], [prose])] + content
    } else {
        row.children[1].children[0].children = content
    }
    let pane = try #require(panes([session("main", [row])]).first)
    let prompt = try #require(Devin.transcript(pane.turns, streaming: false).passages.first?.message)
    #expect(prompt.text == "Compare\nResult\nPlease.")
    #expect(prompt.tables.count == 1)
}

@Test func devinReassemblesFlattenedCodeByLine() throws {
    var fence = Node(id: "block", role: "AXGroup", subrole: "AXCodeStyleGroup", classes: ["block"],
                     children: [text("one", "a = "), text("two", "3"), text("three", "print(a)")])
    Devin.groupCodeLines(in: &fence) { CGRect(x: 0, y: $0 == "three" ? 24 : 6, width: 7, height: 14) }
    let row = message("a", "Devin message", [fence])
    let pane = try #require(panes([session("main", [row])]).first)
    let reply = try #require(Devin.transcript(pane.turns, streaming: false).passages.first)
    #expect(reply.message.text == "a = 3\nprint(a)")
    #expect(reply.message.codeRanges == [NSRange(location: 0, length: 14)])
    #expect(reply.runs.map(\.range.location) == [0, 4, 6])
}

@Test func devinNamedAgentsRequireAnAssistantMessageRow() throws {
    let reply = message("a", "Example Bot message", [text("s", "Ready.")])
    var unrelated = message("b", "Other message", [text("discard", "Ignore this.")])
    unrelated.classes.remove("gap-1")
    var user = message("c", "User message", [text("ignore", "Unidentified prompt")])
    user.text = "Unknown message"
    let pane = try #require(panes([session("main", [unrelated, user, reply])]).first)
    let transcript = Devin.transcript(pane.turns, streaming: true)
    #expect(transcript.passages.map(\.message.role) == [.assistant])
    #expect(transcript.passages.map(\.message.text) == ["Ready."])
    #expect(transcript.isStreaming)
}
