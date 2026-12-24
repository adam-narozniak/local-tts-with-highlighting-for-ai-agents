import Foundation
import Testing
@testable import ChatGPTAccess

private let viewport = CGRect(x: 285, y: -1004, width: 1568, height: 890)
private let column = CGRect(x: 701, y: -1050, width: 736, height: 904)
private let prompt = ChatMessage(id: "user", role: .user, text: "Question")
private let reply = ChatMessage(id: "assistant", role: .assistant, text: "Reply")

@Test func bothSpeakersUseColumnAndOriginalFirstLine() {
    let layout = MessageAnchors(viewport: viewport, column: column)
    let bubble = CGRect(x: 1181, y: -740, width: 240, height: 17)
    let list = CGRect(x: 739, y: -662, width: 610, height: 64)
    let anchors = layout.visible(in: [prompt, reply]) { $0.id == prompt.id ? bubble : list }
    #expect(anchors[prompt.id]?.minX == 701)
    #expect(anchors[prompt.id]?.midY == bubble.midY)
    #expect(anchors[reply.id]?.minX == 701)
    #expect(anchors[reply.id]?.midY == list.minY + 8.5)
    let alone = layout.visible(in: [prompt]) { _ in bubble }
    #expect(alone[prompt.id] == anchors[prompt.id])
}

@Test func clippedFirstLineDoesNotBecomeAStickyButton() {
    let layout = MessageAnchors(viewport: viewport, column: column)
    for box in [
        CGRect(x: 701, y: -1004, width: 500, height: 1),
        CGRect(x: 701, y: -1004, width: 500, height: 230),
        CGRect(x: 701, y: -1014, width: 500, height: 41),
        CGRect(x: 701, y: -124, width: 500, height: 64)
    ] {
        #expect(layout.visible(in: [reply]) { _ in box }.isEmpty)
    }
}

@Test func narrowAndResizedGuttersDoNotDependOnBubbleIndent() {
    let narrow = CGRect(x: 285, y: -1004, width: 742, height: 890)
    let bubble = CGRect(x: 750, y: -740, width: 210, height: 17)
    let dynamic = MessageAnchors(viewport: narrow, column: CGRect(x: 318, y: -1050, width: 676, height: 800))
    #expect(dynamic.visible(in: [prompt]) { _ in bubble }[prompt.id]?.minX == 318)
    let fallback = MessageAnchors(viewport: narrow, column: nil)
    #expect(fallback.visible(in: [prompt]) { _ in bubble }[prompt.id]?.minX == 312)
}

@Test func samplingLongChatsOnlyQueriesVisibleMessagesAndSearchPath() {
    let layout = MessageAnchors(viewport: viewport, column: column)
    let chat = (0..<4096).map { ChatMessage(id: String($0), role: .assistant, text: "Reply") }
    var samples = 0
    let result = layout.visible(in: chat) { message in
        samples += 1
        let y = viewport.minY + CGFloat(Int(message.id)! - 3500) * 100 + 50
        if y >= viewport.maxY { return CGRect(x: column.minX, y: viewport.maxY - 1, width: 400, height: 1) }
        return CGRect(x: column.minX, y: y, width: 400, height: 18)
    }
    #expect(result.count == 9)
    #expect(result["3500"]?.minY == viewport.minY + 50)
    #expect(result["3508"]?.minY == viewport.minY + 850)
    #expect(samples <= 23)
}

@Test func pointSearchIncludesClippedTurnAndSkipsDistantTurns() {
    let chat = (0..<4096).map { ChatMessage(id: String($0), role: .assistant, text: "Reply") }
    var samples = 0
    let turns = MessageAnchors.candidates(at: viewport.minY + 45, in: chat) { message in
        samples += 1
        let y = viewport.minY + CGFloat(Int(message.id)! - 3500) * 100 - 20
        return CGRect(x: 701, y: max(y, viewport.minY), width: 400, height: y < viewport.minY ? 1 : 17)
    }
    #expect(turns.map(\.id) == ["3500"])
    #expect(samples <= 13)
    #expect(MessageAnchors.candidates(at: 0, in: [prompt, reply]) { _ in nil }.count == 2)
    #expect(MessageAnchors.candidates(at: 0, in: [prompt, reply]) { _ in column.offsetBy(dx: 0, dy: 1200) }.isEmpty)
}

@Test func scrollingColumnUsesOneGlyphAsRowsEnterAndLeave() throws {
    let layout = MessageAnchors(viewport: viewport, column: column)
    let messages = (0..<200).map { ChatMessage(id: String($0), role: .assistant, text: "Example") }
    var group = ScrollingButtons()
    var reads = 0
    var shift: CGFloat = 0
    func glyph(_ message: ChatMessage) -> CGRect {
        reads += 1
        let y = viewport.minY + CGFloat(Int(message.id)! - 90) * 100 + 50 + shift
        return CGRect(x: 990, y: y, width: 7, height: 18)
    }
    let initialSample = group.positions(in: messages, layout: layout, glyph: glyph)
    let initial = try #require(initialSample)
    #expect(initial.count == 9)
    #expect(reads <= 32)
    for step: CGFloat in [-10, -60, -125, -317, -410, -100, 0, 170, 390] {
        shift = step
        reads = 0
        let rowsSample = group.positions(in: messages, layout: layout, glyph: glyph)
        let rows = try #require(rowsSample)
        #expect(reads == 1)
        let actual = layout.visible(in: messages, firstRun: glyph)
        #expect(rows == actual)
    }
    shift = -1200
    reads = 0
    let refreshedSample = group.positions(in: messages, layout: layout, glyph: glyph)
    let refreshed = try #require(refreshedSample)
    #expect(reads > 1)
    #expect(refreshed == layout.visible(in: messages, firstRun: glyph))
}

@Test func scrollingColumnRejectsMixedUpdatesAndMissingGlyphs() throws {
    let layout = MessageAnchors(viewport: viewport, column: column)
    var group = ScrollingButtons()
    var moved = false
    var reads = 0
    func glyph(_ message: ChatMessage) -> CGRect {
        let first = message.id == prompt.id
        return CGRect(x: 707, y: (first ? -920 : -750) + (moved ? -30 : 0), width: 8, height: 18)
    }
    let mixed = group.positions(in: [prompt, reply], layout: layout) { message in
        if message.id == reply.id {
            reads += 1
            if reads == 2 { moved = true }
        }
        return glyph(message)
    }
    #expect(mixed == nil)
    #expect(group.positions(in: [prompt, reply], layout: layout, glyph: { _ in nil }) == nil)
    let recoveredSample = group.positions(in: [prompt, reply], layout: layout, glyph: glyph)
    let recovered = try #require(recoveredSample)
    #expect(recovered[reply.id]?.minY == -780)
    #expect(recovered[prompt.id]?.minY == -950)

    let resized = MessageAnchors(viewport: viewport, column: column.offsetBy(dx: 30, dy: 0))
    let changedSample = group.positions(in: [prompt, reply], layout: resized) { message in
        glyph(message).offsetBy(dx: 30, dy: message.id == reply.id ? 50 : 0)
    }
    let changed = try #require(changedSample)
    #expect(changed[reply.id]?.minY == -730)
    #expect(changed[prompt.id]?.minX == column.minX + 30)
}

@Test func scrollingSingleLongReplyCanReturnFromAboveWithoutRebuildingTheColumn() throws {
    let layout = MessageAnchors(viewport: viewport, column: column)
    var group = ScrollingButtons()
    var y: CGFloat = viewport.minY - 2400
    var calls = 0
    func glyph(_ message: ChatMessage) -> CGRect {
        calls += 1
        return CGRect(x: 742, y: y, width: 10, height: 18)
    }
    let firstSample = group.positions(in: [reply], layout: layout, glyph: glyph)
    let first = try #require(firstSample)
    #expect(first.isEmpty)
    calls = 0
    y += 180
    let stillAboveSample = group.positions(in: [reply], layout: layout, glyph: glyph)
    let stillAbove = try #require(stillAboveSample)
    #expect(stillAbove.isEmpty)
    #expect(calls == 1)
    y = viewport.minY + 45
    let returnedSample = group.positions(in: [reply], layout: layout, glyph: glyph)
    let returned = try #require(returnedSample)
    #expect(returned[reply.id]?.minY == y)
}
