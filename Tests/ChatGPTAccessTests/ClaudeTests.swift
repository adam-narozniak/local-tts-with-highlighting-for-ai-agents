import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess

private func group(_ id: String, _ classes: Set<String> = [], _ children: [Node] = [], subrole: String = "") -> Node {
    Node(id: id, role: "AXGroup", subrole: subrole, classes: classes, children: children)
}

private func label(_ id: String, _ text: String) -> Node {
    Node(id: id, role: "AXHeading", classes: ["sr-only"], text: text)
}

private func leaf(_ id: String, _ text: String) -> Node {
    Node(id: id, role: "AXStaticText", text: text)
}

private func article(_ id: String, _ children: [Node]) -> Node {
    group(id, ["group/message-row"], children, subrole: "AXDocumentArticle")
}

private func feed(_ children: [Node]) -> Node {
    group("feed", [], children, subrole: "AXApplicationGroup")
}

private func code(_ children: [Node]) -> Node {
    group("code", ["h-full", "overflow-y-auto", "overflow-x-hidden", "[scrollbar-gutter:stable_both-edges]"], children)
}

private func prompt() -> Node {
    article("prompt", [
        label("you", "You said: summary only"),
        group("user-row", ["group/message-row", "items-end"], [
            group("bubble", ["cds-message-bubble"], [
                group("fold", ["cds-message-foldable"], [
                    group("lines", ["whitespace-pre-wrap", "break-words"], [leaf("question", "Show me 🧩.")])
                ])
            ]),
            Node(id: "actions", role: "AXToolbar", children: [leaf("copy", "Copy")])
        ])
    ])
}

private func answer(_ text: String) -> Node {
    article("answer", [group("row", ["group/message-row"], [
        label("claude", "Claude responded: outline"),
        group("body", ["prose"], [
            group("p", [], [leaf("line", text)]),
            group("formula", ["katex"], [leaf("math", "x")], subrole: "AXDocumentMath"),
            group("p2", [], [leaf("look", "See "), Node(id: "link", role: "AXLink", text: "the guide")])
        ]),
        group("other", [], [leaf("reactions", "Feedback")])
    ])])
}

@Test func claudeChatKeepsVisibleTextAndUTF16Sources() throws {
    #expect(ChatApp(rawValue: "com.anthropic.claudefordesktop") == .claude)
    #expect(ChatApp(rawValue: "com.anthropic.claudefordesktop.helper") == nil)
    let rows = Claude.turns(in: feed([prompt(), answer("One 🧩.")]))
    let result = Claude.transcript(rows, streaming: true)
    #expect(result.passages.map(\.message.role) == [.user, .assistant])
    #expect(result.passages.first?.message.text == "Show me 🧩.")
    let reply = try #require(result.passages.last)
    #expect(reply.message.id == "answer")
    #expect(reply.message.text == "One 🧩.\nSee the guide")
    #expect(reply.runs.last?.isLink == true)
    let selection = try #require(reply.selected("🧩.\nSee the"))
    #expect(selection.runs.map(\.sourceStart) == [4, 0, 0])
    #expect(selection.runs.last?.range == NSRange(location: 8, length: 3))
    #expect(result.isStreaming)
    #expect(!Claude.transcript(Claude.turns(in: feed([prompt()])), streaming: true).isStreaming)
}

@Test func claudeRejectsUnrelatedArticlesAndNeverBorrowsTheLastSpeaker() {
    let unrelated = group("article", [], [label("fake", "Claude responded"), answer("hidden")],
                          subrole: "AXDocumentArticle")
    let body = group("file", ["prose"], [leaf("line", "Hidden")])
    let unknown = article("other", [label("unknown", "Unrecognized"), body])
    let editable = Node(id: "edit", role: "AXTextArea", children: [answer("draft")])
    let embedded = Node(id: "web", role: "AXWebArea", children: [answer("web")])
    let rows = Claude.turns(in: feed([unrelated, prompt(), body, unknown, editable, embedded,
                                     group("hidden", ["hidden"], [answer("invisible")])]))
    #expect(rows.map(\.id) == ["prompt"])
    #expect(Claude.turns(in: group("file", [], [prompt()])).isEmpty)
    #expect(Claude.turns(in: feed([article("bad", [label("x", "You said"), body])])).isEmpty)
    #expect(!Claude.isStopButton("Stop dictation"))
}

@Test func claudeCodeKeepsProseAndFencedCodeAcrossToolCards() throws {
    let question = group("prompt", ["epitaxy-user-turn"], [
        group("q", ["text-prose", "whitespace-pre-wrap"], [leaf("words", "An example?")]),
        group("uploads", ["epitaxy-user-attachments"], [leaf("file", "attachment")])
    ])
    func markdown(_ id: String, _ text: String) -> Node {
        group(id, ["prose"], [group(id + "-p", [], [leaf(id + "-text", text)])])
    }
    let source = group("fence", ["epitaxy-codeblock"], [
        group("toolbar", ["sticky"], [leaf("language", "Swift")]),
        group("lines", [], [leaf("src", "let x = 1")], subrole: "AXCodeStyleGroup")
    ])
    let skip = ["epitaxy-tool-card-in-flow", "epitaxy-approval-card", "epitaxy-diff",
                "epitaxy-question-card", "epitaxy-notice-row", "epitaxy-document-prose"]
    let tools = skip.map { group($0, [$0], [markdown("tool", "Not spoken")]) }
    let reply = article("r", [label("start", "Claude responded"), markdown("before", "First.")] + tools + [
        group("code", ["prose"], [source]), markdown("after", "Done.")
    ])
    let result = Claude.transcript(Claude.turns(in: code([article("u", [question]), reply])), streaming: true)
    #expect(result.passages.map(\.message.text) == ["An example?", "First.\nlet x = 1\nDone."])
    let message = try #require(result.passages.last?.message)
    #expect(message.codeRanges == [NSRange(location: 7, length: 9)])
    #expect(Reading([message.passage], policy: .skip).text == "First.\n\nDone.")
    #expect(result.isStreaming)
}

@Test func claudeDesktopScopesStreamingAndFocusToTheFrame() throws {
    let editor = Node(id: "draft", role: "AXTextArea", classes: ["ProseMirror"])
    let composer = group("composer", [], [editor, Node(id: "stop", role: "AXButton", text: "Stop (Esc)")],
                         subrole: "AXApplicationGroup")
    let main = group("main", ["dframe-pane", "dframe-pane-primary"], [
        group("top", ["shell-title-row"]), feed([prompt(), answer("Hi.")]),
        group("foot", [], [composer], subrole: "AXSectionFooter")
    ])
    let side = group("other", ["dframe-pane"], [
        group("input", ["epitaxy-prompt-input"], [
            Node(id: "empty", role: "AXTextArea", children: [leaf("draft-text", "Private draft")])
        ])
    ])
    let navigation = group("links", [], [main], subrole: "AXLandmarkNavigation")
    let nested = Node(id: "embed", role: "AXWebArea", children: [main])
    let web = Node(id: "root", role: "AXWebArea", children: [navigation, nested, main, side])
    let panes = Claude.panes(in: Node(id: "window", role: "AXWindow", children: [web]))
    try #require(panes.count == 2)
    #expect(panes[0].primary && panes[0].streaming)
    #expect(panes[0].viewport == "feed" && panes[0].header == "top")
    #expect(panes[0].editors == ["draft"] && panes[0].footer == "foot")
    #expect(panes[0].turns.map(\.id) == ["prompt", "answer"])
    #expect(!panes[1].primary && !panes[1].streaming)
    #expect(panes[1].turns.isEmpty && panes[1].editors == ["input"])
    #expect(Claude.panes(in: main).isEmpty)
}

@Test func claudeCodeSeparatesStandalonePromptsAcrossRepliesAndInterruptions() {
    func bubble(_ id: String) -> Node {
        group(id, ["epitaxy-user-turn"], [
            label(id + "-heading", "You said: summary"),
            group(id + "-p", ["text-prose", "whitespace-pre-wrap"], [leaf(id + "-text", id)])
        ])
    }
    let thread = code([
        label("initial", "You said"), bubble("First"),
        label("reply", "Claude responded"), group("words", ["prose"], [leaf("a", "Answer.")]),
        bubble("Second"), bubble("Third")
    ])
    let result = Claude.transcript(Claude.turns(in: thread), streaming: true)
    #expect(result.passages.map(\.message.id) == ["initial", "reply", "Second", "Third"])
    #expect(result.passages.map(\.message.text) == ["First", "Answer.", "Second", "Third"])
    #expect(!result.isStreaming)
}

@Test func claudeCodeKeepsVirtualRowsOfOneReplyTogether() throws {
    let tools = group("tools", ["epitaxy-tool-card-in-flow"], [leaf("terminal", "Ignored")])
    func messageRow(_ id: String, _ body: String) -> Node {
        group(id, ["group/message-row"], [group(id + "-body", ["prose"], [leaf(id + "-word", body)])])
    }
    let thread = code([
        article("a", [label("opening", "Claude responded"), tools]),
        messageRow("middle", "First."),
        group("split", ["flow-root"], [tools, messageRow("end", "Finished.")]),
        article("u", [group("prompt", ["epitaxy-user-turn"], [leaf("question", "Again?")])]),
        article("b", [tools]),
        messageRow("last", "Done.")
    ])
    let turns = Claude.turns(in: thread)
    let reply = Claude.transcript(turns, streaming: true)
    #expect(reply.passages.map(\.message.id) == ["a", "u", "b"])
    #expect(reply.passages.map(\.message.text) == ["First.\nFinished.", "Again?", "Done."])
    #expect(reply.isStreaming)
    #expect(Claude.turns(in: feed(thread.children)).isEmpty)
}

@Test func claudeCodeKeepsFlattenedUserListsAndTheirMarkers() throws {
    let list = Node(id: "list", role: "AXList", classes: ["epitaxy-user-list", "text-prose", "whitespace-pre-wrap"],
                    children: [group("item", [], [Node(id: "marker", role: "AXListMarker", text: "1. "),
                                                  leaf("text", "Check spelling.")])])
    let intro = group("intro", ["text-prose", "whitespace-pre-wrap"], [leaf("lead", "Please:")])
    let rows = Claude.turns(in: code([article("one", [label("u1", "You said"), intro, list]),
                                    article("two", [label("u2", "You said"), list])]))
    let result = Claude.transcript(rows, streaming: false)
    #expect(result.passages.map(\.message.text) == ["Please:\nCheck spelling.", "Check spelling."])
    #expect(result.passages.first?.runs.last?.listMarkers == ["1. "])
}

@Test func claudeCodeSeparatesFencedSourceFromExecutionOutput() throws {
    let fence = group("source", ["epitaxy-diff", "epitaxy-fence"], [
        group("lines", ["epitaxy-code-card"], [leaf("code", "echo hello")])
    ])
    let output = group("terminal", ["epitaxy-card-outline-overlay", "text-code", "overflow-y-auto", "max-h-40"],
                       [leaf("result", "hello")])
    let block = group("block", ["epitaxy-codeblock"], [
        group("source-wrapper", ["epitaxy-codeblock-source"], [fence]), output
    ])
    let row = article("answer", [label("heading", "Claude responded"), group("words", ["prose"], [
        group("intro", [], [leaf("first", "Run:")]), block,
        group("diff", ["epitaxy-diff"], [leaf("change", "Edit")]),
        group("end", [], [leaf("last", "Done.")])
    ])])
    let result = Claude.transcript(Claude.turns(in: code([row])), streaming: false)
    let reply = try #require(result.passages.first?.message)
    #expect(reply.text == "Run:\necho hello\nDone.")
    #expect(reply.codeRanges == [NSRange(location: 5, length: 10)])
    #expect(Reading([reply.passage], policy: .skip).text == "Run:\n\nDone.")
    #expect(Claude.excluded(output))
    #expect(!Claude.excluded(fence))
}

@Test func claudeCodeReadsMountedContinuationWhenOpeningArticleUnloads() {
    func row(_ id: String, _ text: String) -> Node {
        group(id, ["flow-root"], [
            group(id + "-group", ["group/msg", "group/message-row"], [
                group(id + "-prose", ["prose"], [leaf(id + "-text", text)])
            ])
        ])
    }
    let continuation = [
        row("middle", "Part two."),
        group("tool", ["epitaxy-tool-card-in-flow"], [row("hidden", "Output")]),
        row("end", "Finished.")
    ]
    let thread = code(continuation + [prompt(), article("new", [row("reply", "Another answer.")])])
    let result = Claude.transcript(Claude.turns(in: thread), streaming: true)
    #expect(result.passages.map(\.message.id) == ["middle", "prompt", "new"])
    #expect(result.passages.map(\.message.text) == ["Part two.\nFinished.", "Show me 🧩.", "Another answer."])
    #expect(Claude.turns(in: feed(continuation)).isEmpty)
    #expect(Claude.turns(in: code([group("file", ["prose"], [leaf("plain", "Unscoped")])])).isEmpty)
}

@Test func claudeNestedCodeSideSessionOwnsItsFocusAndStopButton() throws {
    let composer = group("side-input", ["epitaxy-prompt-input"])
    let stop = Node(id: "stop", role: "AXButton", text: "Stop")
    for populated in [false, true] {
        let messages = populated ? [article("side-reply", [group("side-body", ["prose"], [leaf("s", "Side.")])])] : []
        let scroll = group("side-scroll", ["h-full", "overflow-x-hidden", "[contain:strict]",
                                           "[scrollbar-gutter:stable_both-edges]"], messages)
        let side = group("side", ["epitaxy-side-chat"], [scroll, composer, stop], subrole: "AXApplicationGroup")
        let main = group("main", ["dframe-pane", "dframe-pane-primary"], [
            code([answer("Main.")]), group("main-input", ["epitaxy-prompt-input"]), side
        ])
        let panes = Claude.panes(in: Node(id: "web", role: "AXWebArea", children: [main]))
        try #require(panes.count == 2)
        #expect(panes[0].primary && !panes[0].streaming && panes[0].editors == ["main-input"])
        #expect(panes[0].turns.map(\.id) == ["answer"])
        #expect(!panes[1].primary && panes[1].streaming && panes[1].editors == ["side-input"])
        #expect(panes[1].container == "side")
        #expect(panes[1].turns.map(\.id) == (populated ? ["side-reply"] : []))
    }
}
