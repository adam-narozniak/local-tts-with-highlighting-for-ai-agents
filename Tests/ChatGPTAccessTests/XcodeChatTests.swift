import Foundation
import struct ReaderCore.Reading
import Testing
@testable import ChatGPTAccess

private func xcodeHost(submit: String = "arrow.up") -> Node {
    let list = Node(id: "list", role: "AXOpaqueProviderGroup", subrole: "AXOpaqueProviderList")
    return Node(id: "host", role: "AXGroup", subrole: "AXHostingView", children: [
        Node(id: "viewport", role: "AXScrollArea", children: [list]),
        Node(id: "draft", role: "AXScrollArea", children: [Node(id: "input", role: "AXUnknown")]),
        Node(id: "attach", role: "AXMenuButton", identifier: "paperclip"),
        Node(id: "submit", role: "AXButton", identifier: submit)
    ])
}

@Test func xcodeRequiresNativeEditorChatAndIsolatesStopFromToolbar() throws {
    #expect(ChatApp(rawValue: "com.apple.dt.Xcode") == .xcode)
    #expect(ChatApp(rawValue: "com.apple.dt.Xcode.Beta") == nil)
    let idle = try #require(XcodeChat.pane(in: xcodeHost()))
    #expect(idle.list.id == "list" && idle.viewport.id == "viewport" && !idle.streaming)
    #expect(XcodeChat.pane(in: xcodeHost(submit: "stop.fill"))?.streaming == true)
    #expect(XcodeChat.pane(in: xcodeHost(submit: "stop")) == nil)
    for index in xcodeHost().children.indices {
        var incomplete = xcodeHost()
        incomplete.children.remove(at: index)
        #expect(XcodeChat.pane(in: incomplete) == nil)
    }
    var scrolled = xcodeHost()
    scrolled.children.insert(Node(id: "jump", role: "AXButton", identifier: "chevron.down"), at: 0)
    #expect(XcodeChat.pane(in: scrolled)?.jumpID == "jump")
    #expect(idle.jumpID == nil)
    var progress = xcodeHost(submit: "stop.fill")
    progress.children.remove(at: 1)
    progress.children[0].children.append(Node(id: "status", role: "AXUnknown"))
    #expect(XcodeChat.pane(in: progress) == nil)
    var editor = xcodeHost()
    editor.children[0].children = [Node(id: "code", role: "AXTextArea", text: "editor")]
    #expect(XcodeChat.pane(in: editor) == nil)
    var ambiguous = xcodeHost()
    ambiguous.children.append(ambiguous.children[0])
    #expect(XcodeChat.pane(in: ambiguous) == nil)
}

@Test func xcodeKeepsPromptMenuDistinctFromProseAndMetadata() {
    #expect(XcodeChat.speaker(actions: ["AXShowMenu", "AXShowMenu", "AXScrollToVisible"]) == .user)
    #expect(XcodeChat.speaker(actions: ["AXShowMenu", "AXScrollToVisible"]) == .assistant)
    #expect(XcodeChat.speaker(actions: ["AXScrollToVisible"]) == nil)
    #expect(XcodeChat.speaker(actions: ["AXScrollToVisible", "AXPress"]) == nil)
    let duration = ["AXScrollToVisible", "AXIncrement", "AXDecrement", "AXDelete", "AXShowMenu", "AXCancel", "AXPress"]
    #expect(XcodeChat.speaker(actions: duration) == nil)
}

@Test func xcodeGroupsSplitStreamingAnswersWithoutReusingIdenticalReplies() throws {
    let question = Node(id: "q", role: "AXStaticText", text: "Question")
    let again = Node(id: "q2", role: "AXStaticText", text: "Question")
    let start = Node(id: "s", role: "AXStaticText", text: "A 🎧 test.")
    let code = Node(id: "code", role: "AXStaticText", subrole: "AXCodeStyleGroup", text: "f()")
    let end = Node(id: "end", role: "AXStaticText", text: "Done.")
    let previous = XcodeChat.turns([(.user, question), (.assistant, start)])
    let initial = Transcript(turns: previous, streaming: true)
    let new = Node(id: "new", role: "AXStaticText", text: start.text)
    let full = Transcript(turns: XcodeChat.turns([
        (.user, question), (.assistant, new), (.assistant, code), (.assistant, end),
        (.user, again), (.assistant, start)
    ], continuing: previous), streaming: false)
    #expect(initial.isStreaming && !full.isStreaming)
    #expect(full.passages.map(\.message.role) == [.user, .assistant, .user, .assistant])
    let answer = full.passages[1]
    #expect(answer.message.id == initial.passages.last?.message.id)
    #expect(answer.message.id != full.passages.last?.message.id)
    #expect(answer.message.codeRanges == [NSRange(location: start.text.utf16.count + 1, length: 3)])
    #expect(Reading([answer.message.passage], policy: .stop).text == start.text)
    #expect(Reading([answer.message.passage], policy: .skip).text == start.text + "\n\nDone.")
    #expect(Reading([answer.message.passage], policy: .read).text == start.text + "\nf()\nDone.")
}

@Test func xcodeFollowsAttributedLinksAndExactSelectionsInRepeatedText() throws {
    let styled = NSMutableAttributedString(string: "🎧 link then link")
    let second = (styled.string as NSString).range(of: "link", options: .backwards)
    styled.addAttribute(.init("AXLink"), value: "https://example.com", range: second)
    let leaf = Node(id: "text", role: "AXStaticText", text: styled.string, inlineLinks: XcodeChat.links(in: styled))
    let turns = XcodeChat.turns([(.assistant, leaf)])
    let passage = try #require(Transcript(turns: turns, streaming: false).passages.first)
    let selected = try #require(passage.selected(range: second))
    #expect(selected.message.text == "link")
    #expect(selected.runs.first?.sourceStart == second.location)
    #expect(OpenCode.markingLinks(in: selected).runs.first?.isLink == true)
    #expect(OpenCode.markingLinks(in: passage).runs.filter(\.isLink).map(\.range) == [second])
}

@Test func xcodeExcludesFooterButtonsFromCodeSpeech() {
    let key = NSAttributedString.Key("AXFont")
    let code = NSAttributedString(string: "print(1)", attributes: [key: ["AXFontFamily": "SF Mono"]])
    let footer = NSAttributedString(string: "Actions", attributes: [key: ["AXFontFamily": ".AppleSystemUIFont"]])
    #expect(XcodeChat.isCodeCard(code))
    #expect(!XcodeChat.isCodeCard(footer))
    #expect(!XcodeChat.isCodeCard(NSAttributedString(string: "")))
}

@Test func xcodeKeepsTheReplyPrefixWhenTheNativeListUnloadsThePromptAndFirstBlock() throws {
    let q = Node(id: "q", role: "AXStaticText", text: "Question")
    let start = Node(id: "a", role: "AXStaticText", text: "First.")
    let next = Node(id: "b", role: "AXStaticText", text: "Next.")
    let end = Node(id: "c", role: "AXStaticText", text: "End.")
    let first = XcodeChat.turns([(.user, q), (.assistant, start), (.assistant, next)])
    let current = XcodeChat.turns([(.assistant, next), (.assistant, end)], continuing: first)
    #expect(current.first?.id == first.last?.id)
    #expect(current.first?.content.map(\.id) == ["a", "b", "c"])
    let other = Node(id: "b", role: "AXStaticText", text: "Other.")
    #expect(XcodeChat.turns([(.assistant, other)], continuing: first).first?.id != first.last?.id)
    #expect(XcodeChat.turns([(.assistant, end)], continuing: first).first?.id != first.last?.id)
    #expect(ChatPane.side("list").canAnchorLastLine(in: .xcode))
}

@Test func xcodeWaitsForAnimatedProseBeforeAcceptingTheNextCodeCard() {
    let line = Node(id: "a", role: "AXStaticText", text: "First.")
    let code = Node(id: "b", role: "AXStaticText", subrole: "AXCodeStyleGroup", text: "first()")
    var pending = Node(id: "c", role: "AXStaticText")
    let next = Node(id: "d", role: "AXStaticText", subrole: "AXCodeStyleGroup", text: "next()")
    func scan() -> Transcript {
        Transcript(turns: XcodeChat.turns([(.assistant, line), (.assistant, code),
                                           (.assistant, pending), (.assistant, next)]), streaming: true)
    }
    #expect(scan().passages.first?.message.text == "First.\nfirst()")
    pending.text = "Then."
    #expect(scan().passages.first?.message.text == "First.\nfirst()\nThen.\nnext()")
}

@Test func xcodeKeepsEarlierAndLaterReplyIDsWhenMoreParagraphsMount() throws {
    let question = Node(id: "q", role: "AXStaticText", text: "Question")
    let intro = Node(id: "intro", role: "AXStaticText", text: "Opening")
    let body = Node(id: "body", role: "AXStaticText", text: "Detail")
    let next = Node(id: "q2", role: "AXStaticText", text: "Again")
    let last = Node(id: "last", role: "AXStaticText", text: "Detail")
    let middle: [(ChatRole, Node)] = [(.assistant, body), (.user, next), (.assistant, last)]
    let slice = XcodeChat.turns(middle)
    let expanded = XcodeChat.turns([(.user, question), (.assistant, intro)] + middle, continuing: slice)
    #expect(expanded[1].id == slice[0].id)
    #expect(expanded[3].id == slice[2].id)
    let accepted = try #require(Transcript(turns: slice, streaming: false).passages.first)
    let updated = Transcript(turns: expanded, streaming: false).passages[1]
    #expect(updated.geometry(for: accepted.message)?.runs.first?.sourceID == body.id)
    let clipped = XcodeChat.turns(middle, continuing: expanded)
    #expect(clipped.first?.id == slice.first?.id)
    #expect(clipped.first?.content.map(\.id) == ["intro", "body"])
}

@Test func xcodeRemountedPromptAndOpeningKeepTheInteriorOfALongReply() throws {
    func text(_ id: String, _ value: String) -> Node { Node(id: id, role: "AXStaticText", text: value) }
    let parts: [(ChatRole, Node)] = (0..<14).map { index in
        let code = index.isMultiple(of: 2)
        return (.assistant, Node(id: "block-\(index)", role: "AXStaticText",
                                 subrole: code ? "AXCodeStyleGroup" : "", text: code ? "f()" : "Repeat."))
    }
    let stream = XcodeChat.turns([(.user, text("q", "Question")), (.assistant, text("first", "Start."))] + parts)
    let bottom = XcodeChat.turns(Array(parts.dropFirst()) + [(.assistant, text("last", "Done."))],
                                 continuing: stream)
    let accepted = try #require(Transcript(turns: bottom, streaming: false).passages.first)
    #expect(accepted.message.id == stream.last?.id)
    let top = XcodeChat.turns([(.user, text("q2", "Question")), (.assistant, text("rebuilt", "Start."))] + parts,
                              continuing: bottom)
    let remounted = try #require(Transcript(turns: top, streaming: false).passages.last)
    #expect(remounted.message.id == accepted.message.id)
    let mapped = remounted.geometry(for: accepted.message)
    #expect(mapped?.runs.contains(where: { $0.sourceID == "block-9" }) == true)

    // One recycled interior item is insufficient evidence across two prompts.
    let other = XcodeChat.turns([(.user, text("q3", "Other")), (.assistant, text("other", "Other.")), parts[4]],
                                continuing: bottom)
    #expect(other.last?.id != accepted.message.id)
}
