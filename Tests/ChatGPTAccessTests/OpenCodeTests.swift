import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess

private func view(_ key: String, _ children: [Node], role: String = "AXGroup") -> Node {
    var node = Node(id: "source-\(key)", role: role, children: children, identifier: key)
    OpenCode.normalize(&node)
    return node
}

private func paragraph(_ id: String, _ text: String) -> Node {
    var node = Node(id: id, role: "AXStaticText", text: text, identifier: "b0")
    OpenCode.normalize(&node)
    return node
}

private func timeline(_ rows: [Node], busy: Bool = false) -> Transcript {
    let document = Node(id: "doc", role: "AXGroup", subrole: "AXDocument", children: rows, identifier: "timeline")
    return Transcript(turns: OpenCode.turns(in: document, sessionID: "123:scroll-active"), streaming: busy)
}

@Test func openCodeRequiresARecognizedTimelineAndPairedBodies() {
    #expect(ChatApp(rawValue: "ai.opencode.desktop") == .openCode)
    #expect(ChatApp(rawValue: "ai.opencode.desktop.helper") == nil)
    var prompt = paragraph("prompt", "Try it")
    prompt.identifier = "text-msg_a"
    let user = view("u-msg_a", [view("turn-heading", [paragraph("duplicate", "Try it")]),
                                view("bubble", [prompt]), view("prompt-footer", [paragraph("time", "Today")])])
    let noise = paragraph("other", "Omit")
    let wrong = view("t-msg_b-1", [view("t-msg_other-1-markdown", [noise])])
    let rows = [user, view("composer", [noise]), view("th-msg_a", [noise]), view("c-msg_a-1", [noise]), wrong]
    #expect(OpenCode.turns(in: view("timeline", rows), sessionID: "123:scroll-active").isEmpty)
    let transcript = timeline(rows, busy: true)
    #expect(transcript.passages.map(\.message.text) == ["Try it"])
    #expect(transcript.passages.first?.message.role == .user)
    #expect(!transcript.isStreaming)
}

@Test func openCodeKeepsMountedPartsOfAnAnswerAcrossToolRows() throws {
    let a = view("t-msg_1-0", [view("t-msg_1-0-markdown", [paragraph("p", "One"), paragraph("q", "Two")])])
    let tool = view("c-msg_1-1", [paragraph("diff", "Activity")])
    let b = view("t-msg_1-2", [view("t-msg_1-2-markdown", [paragraph("r", "Three")])])
    let c = view("t-msg_2-0", [view("t-msg_2-0-markdown", [paragraph("s", "Four")])])
    let transcript = timeline([a, tool, b, c], busy: true)
    #expect(transcript.passages.map(\.message.text) == ["One\nTwo\nThree", "Four"])
    #expect(transcript.isStreaming)
    let first = try #require(transcript.passages.first)
    #expect(first.runs.map(\.sourceID) == ["p", "q", "r"])
    #expect(timeline([b]).passages.first?.message.id == first.message.id)
}

@Test func openCodeMapsNativeLinksWithoutDuplicatingOrStealingPlainCaptions() throws {
    var body = paragraph("p", "🧪 Try read then read now")
    let label = (body.text as NSString).range(of: "read", options: .backwards)
    let box = CGRect(x: 120, y: 30, width: 28, height: 18)
    body.inlineLinks = OpenCode.links(in: body.text, labels: [("read", box), ("absent", nil)]) {
        $0 == label ? box : box.offsetBy(dx: -72, dy: 0)
    }
    let reply = view("t-msg_1-0", [view("t-msg_1-0-markdown", [body])])
    let original = try #require(timeline([reply]).passages.first)
    let fresh = try #require(timeline([reply]).passages.first)
    let geometry = try #require(fresh.geometry(for: original.message))
    let passage = OpenCode.markingLinks(in: geometry)
    #expect(passage.message.text == body.text)
    #expect(passage.runs.filter(\.isLink).map(\.range) == [label])
    #expect(passage.runs.last?.sourceStart == NSMaxRange(label))
    let selection = try #require(original.selected("then read now"))
    let selected = OpenCode.markingLinks(in: selection)
    #expect(selected.runs.filter(\.isLink).first?.sourceStart == label.location)
    #expect(selected.runs.last?.range == NSRange(location: 9, length: 4))
}

@Test func openCodeRecognizesSingleLineFencesAndNativeTableHeaders() throws {
    var fence = Node(id: "card", role: "AXGroup", subrole: "AXCodeStyleGroup",
                     children: [view("scroll", [paragraph("sample", "return 42")])])
    OpenCode.normalize(&fence)
    func row(_ key: String, _ values: [String]) -> Node {
        view(key, values.map { view("cell-\($0)", [paragraph($0, $0)], role: "AXCell") }, role: "AXRow")
    }
    let wrapper = view("grid", [row("th", ["Color", "Count"]), view("body", [row("r0", ["Blue", "3"])])])
    let table = view("b1", [view("clip", [view("scroll", [wrapper], role: "AXScrollArea")])], role: "AXTable")
    let reply = view("t-msg_3-0", [view("t-msg_3-0-markdown", [fence, table])])
    let message = try #require(timeline([reply]).passages.first?.message)
    #expect(message.codeRanges == [NSRange(location: 0, length: 9)])
    let text = message.text as NSString
    let headers = ["Color", "Count"].map { text.range(of: $0) }
    let row = ["Blue", "3"].map { text.range(of: $0) }
    #expect(message.tables.first == TableLayout(headers: headers, rows: [row]))
}

@Test func openCodeLeavesBothSidesOfJumpButtonAvailable() {
    let line = CGRect(x: 0, y: 30, width: 120, height: 22)
    let button = CGRect(x: 50, y: 24, width: 32, height: 32)
    let parts = OpenCode.visibleParts(of: line, beside: button)
    #expect(parts.map(\.width) == [50, 38])
    #expect(parts.last?.minX == button.maxX)
    #expect(OpenCode.visibleParts(of: button, beside: button).isEmpty)
    #expect(OpenCode.visibleParts(of: line, beside: button.offsetBy(dx: 0, dy: 38)) == [line])
}

@Test func openCodeMissingOrAmbiguousCaptionBoundsKeepNativeClicks() {
    let text = "🧪 Try read then read now"
    let plain = (text as NSString).range(of: "read")
    let link = (text as NSString).range(of: "read", options: .backwards)
    let box = CGRect(x: 120, y: 30, width: 28, height: 18)
    let labels = [("read", box)]
    #expect(OpenCode.links(in: text, labels: labels) { $0 == link ? box : nil } == [link])
    #expect(OpenCode.links(in: text, labels: labels) { _ in nil } == [plain, link])
    #expect(OpenCode.links(in: text, labels: labels) { _ in box } == [plain, link])
    #expect(OpenCode.links(in: text, labels: labels) { $0 == plain ? box.offsetBy(dx: -72, dy: 0) : nil } == [plain, link])
}

@Test func openCodeRemembersNativeLinkRolesWhileAReplyGrows() throws {
    let label = NSRange(location: 4, length: 6)
    func capture(_ text: String, linked: Bool) throws -> ChatGPTAccess.Passage {
        var node = paragraph("p", text)
        if linked { node.inlineLinks = [label] }
        let row = view("t-msg_1-0", [view("t-msg_1-0-markdown", [node])])
        return try #require(timeline([row]).passages.first)
    }
    let initial = try capture("See Guide.", linked: true)
    let fresh = try capture("See Guide. More.", linked: false)
    let accepted = try #require(fresh.message.retainingOrigins(from: initial.message, skippingCode: true))
    let geometry = try #require(fresh.geometry(for: accepted))
    #expect(geometry.runs.allSatisfy { $0.localRange(for: label) == nil })
    #expect(geometry.runs.contains { NSLocationInRange(11, $0.range) })
    let restored = try capture("See Guide. More.", linked: true)
    let visible = try #require(restored.geometry(for: accepted))
    #expect(visible.runs.contains { $0.localRange(for: label) == label })
}
