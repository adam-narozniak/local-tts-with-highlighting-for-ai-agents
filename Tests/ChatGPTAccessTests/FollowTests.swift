import Foundation
import Testing
@testable import ChatGPTAccess

// The scroll area reaches the bottom of the window. The chat composer
// covers its last 114 points, including the final cells of a visible table.
private let area = CGRect(x: 231, y: -1030, width: 1622, height: 1030)
private let visible = CGRect(x: 231, y: -1004, width: 1622, height: 890)
private let passage = Passage(
    message: ChatMessage(id: "reply", role: .assistant, text: "A\nB\nC\nD"),
    runs: (0..<4).map {
        .init(sourceID: String($0), range: NSRange(location: $0 * 2, length: 1),
              sourceStart: 0, previousID: nil, isCode: false, isLink: false)
    })

private func glyph(_ y: CGFloat) -> CGRect {
    CGRect(x: 700, y: y, width: 10, height: 16)
}

@Test func followRevealsTableWordsBehindComposer() {
    let rows = [glyph(-104), glyph(-104), glyph(-30), glyph(12)]
    let target = passage.followTarget(at: 0, word: rows[0], viewport: visible, scrollArea: area) {
        rows[$0.range.location / 2]
    }
    #expect(target.sourceID == "3")
}

@Test func followChecksTheShortCellBesideAWrappedCell() {
    let tall = CGRect(x: 700, y: 12, width: 70, height: 988)
    let target = passage.followTarget(at: 0, word: glyph(-104), viewport: visible, scrollArea: area) {
        $0.sourceID == "1" ? tall : glyph(12)
    }
    #expect(target.sourceID == "2")
}

@Test func followCanRevealTheLastLineWhenOnlyItsBottomIsClipped() {
    // The final line still has 13 points inside Chromium's scroll area.
    let rows = [glyph(-110), glyph(-73), glyph(-73), glyph(-13)]
    let target = passage.followTarget(at: 0, word: rows[0], viewport: visible, scrollArea: area) {
        rows[$0.range.location / 2]
    }
    #expect(target.sourceID == "3")
}

private func turn(_ id: String, in pane: ChatPane, role: ChatRole = .assistant) -> Passage {
    let runs = (0..<2).map {
        Passage.Run(sourceID: "\(id)-\($0)", range: NSRange(location: $0 * 2, length: 1),
                    sourceStart: 0, previousID: nil, isCode: false, isLink: false)
    }
    return Passage(message: ChatMessage(id: id, role: role, text: "A B"), runs: runs, in: pane)
}

@Test(arguments: [ChatPane.main, .side("tab")])
func followUsesOnlyTheNextOpeningWhenTheReplyEndsBehindTheComposer(pane: ChatPane) {
    let reply = turn("reply", in: pane)
    let next = turn("prompt", in: pane, role: .user)
    let transcript = [reply, next, turn("later", in: pane)]
    var measured = [String]()
    let target = reply.followTarget(at: 0, word: glyph(-105), viewport: visible, scrollArea: area,
                                    transcript: transcript) { run in
        measured.append(run.sourceID)
        return run.sourceID == "reply-1" ? glyph(-47) : glyph(52)
    }
    #expect(measured == ["reply-1", "prompt-0"])
    #expect(target.sourceID == "prompt-0")

    // If even the opening is too far away, do not probe deeper in the chat.
    for box in [nil, glyph(500), glyph(0).offsetBy(dx: 2_000, dy: 0)] {
        let fallback = reply.followTarget(at: 1, word: glyph(-105), viewport: visible, scrollArea: area,
                                         transcript: transcript) { run in
            #expect(run.sourceID == "prompt-0")
            return box
        }
        #expect(fallback.sourceID == "reply-1")
    }
}

@Test func followNeverBorrowsAnOpeningFromAnotherPaneOrAnUnrelatedReading() {
    let main = turn("reply", in: .main)
    let side = turn("prompt", in: .side("other"))
    let selection = turn("selection", in: .main, role: .selection)
    let next = turn("prompt", in: .main, role: .user)
    for (active, transcript) in [(main, [main, side]), (main, [next]), (selection, [selection, next])] {
        let target = active.followTarget(at: 1, word: glyph(-105), viewport: visible, scrollArea: area,
                                         transcript: transcript) { _ in
            Issue.record("Unexpected neighbor lookup")
            return glyph(20)
        }
        #expect(target.sourceID == active.runs[1].sourceID)
    }
}

@Test func followAvoidsDistantAndUnmeasurableTargets() {
    let fallback = passage.followTarget(at: 0, word: glyph(-104), viewport: visible, scrollArea: area) {
        $0.sourceID == "1" ? nil : glyph(500)
    }
    #expect(fallback.sourceID == "0")
    let end = passage.followTarget(at: 3, word: glyph(-104), viewport: visible, scrollArea: area) { _ in nil }
    #expect(end.sourceID == "3")
}

@Test func followKeepsTheOriginalTargetOutsideTheComposer() {
    for word in [nil, glyph(-1250), glyph(-350), glyph(20)] {
        let target = passage.followTarget(at: 0, word: word, viewport: visible, scrollArea: area) { _ in
            Issue.record("Unexpected lookup outside the covered area")
            return glyph(18)
        }
        #expect(target.sourceID == "0")
    }
}

@Test func followBoundsLookupsWhenOffscreenMeasurementsAreMissing() {
    let count = 1_000
    let message = ChatMessage(id: "long", role: .assistant, text: String(repeating: "A", count: count))
    let long = Passage(message: message, runs: (0..<count).map {
        .init(sourceID: String($0), range: NSRange(location: $0, length: 1),
              sourceStart: 0, previousID: nil, isCode: false, isLink: false)
    })
    var probes = 0
    let target = long.followTarget(at: 0, word: glyph(-104), viewport: visible, scrollArea: area) { _ in
        probes += 1
        return nil
    }
    #expect(target.sourceID == "0")
    #expect(probes <= 16)
}
