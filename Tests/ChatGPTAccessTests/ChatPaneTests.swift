import Foundation
import Testing
@testable import ChatGPTAccess

@Test func sideChatRequiresAVisibleTranscriptInATabInsideMain() throws {
    let main = Node(id: "main", role: "AXGroup", subrole: "AXLandmarkMain")
    let aside = Node(id: "right", role: "AXGroup", subrole: "AXLandmarkComplementary")
    let tab = Node(id: "tab", role: "AXGroup", subrole: "AXTabPanel")
    let thread = Node(id: "region", role: "AXGroup", subrole: "AXLandmarkRegion", classes: ["thread-scroll-container"])
    let path = try #require(ChatGPTPath.shell.entering(main))
    #expect(path.pane(for: thread, conversation: false) == .main)
    let right = try #require(path.entering(aside))
    #expect(right.pane(for: thread, conversation: true) == nil)
    let content = try #require(right.entering(tab))
    #expect(content.pane(for: thread, conversation: false) == .side(thread.id))
    #expect(content.pane(for: Node(id: "file", role: "AXGroup", subrole: "AXLandmarkRegion"),
                         conversation: true) == nil)
    #expect(ChatGPTPath.shell.entering(aside) == nil)
    #expect(path.entering(tab) == nil)
    #expect(content.entering(Node(id: "web", role: "AXWebArea")) == nil)
    #expect(content.entering(Node(id: "draft", role: "AXTextArea")) == nil)
    var left = aside
    left.classes = ["app-shell-left-panel"]
    #expect(path.entering(left) == nil)
    for name in ["hidden", "invisible"] {
        var hidden = tab
        hidden.classes = [name]
        #expect(right.entering(hidden) == nil)
    }
    #expect(tab.excluded && aside.excluded)
}

@Test func repeatedSelectionNeedsAnUnambiguousPane() {
    let side = ChatPane.side("right")
    let selection = ChatMessage(id: "selection", role: .selection, text: "Repeated")
    let match = ChatSnapshot(messages: [], selection: selection, isStreaming: false)
    let other = ChatSnapshot(messages: [], selection: nil, isStreaming: false)
    let ambiguous = ChatWindowSnapshot(panes: [.main: match, side: match], focused: nil)
    #expect(ambiguous.selectedPane == nil)
    #expect(ambiguous.commandPane == .main)
    let focused = ChatWindowSnapshot(panes: [.main: match, side: match], focused: side)
    #expect(focused.selectedPane == side && focused.commandPane == side)
    let unique = ChatWindowSnapshot(panes: [.main: other, side: match], focused: .main)
    #expect(unique.selectedPane == side && unique.commandPane == .main)
}

@Test func aLongSideReplyCanUseItsLastLineWithoutCoveringAnotherButton() throws {
    let viewport = CGRect(x: 635, y: 79, width: 867, height: 707)
    let layout = MessageAnchors(viewport: viewport, column: viewport.insetBy(dx: 65, dy: 0))
    let clipped = CGRect(x: 700, y: 79, width: 280, height: 1)
    let last = CGRect(x: 910, y: 690, width: 8, height: 17)
    let reply = ChatMessage(id: "reply", role: .assistant, text: "Long reply")
    let next = ChatMessage(id: "prompt", role: .user, text: "Another turn")
    func anchors(_ end: CGRect, nextY: CGFloat) -> [String: CGRect] {
        let start = CGRect(x: 700, y: nextY, width: 20, height: 17)
        let rows = layout.visible(in: [reply, next]) { $0 == reply ? clipped : start }
        return layout.includingClippedTurn(rows, messages: [reply, next], first: { $0 == reply ? clipped : start },
                                           last: { _ in end })
    }
    let visible = anchors(last, nextY: 740)
    #expect(visible.count == 2 && visible[reply.id]?.minX == 700 && visible[reply.id]?.midY == last.midY)
    #expect(anchors(last, nextY: 720)[reply.id] == nil)
    #expect(anchors(clipped, nextY: 740)[reply.id] == nil)
    #expect(anchors(last.offsetBy(dx: 0, dy: 150), nextY: 910).isEmpty)
}
