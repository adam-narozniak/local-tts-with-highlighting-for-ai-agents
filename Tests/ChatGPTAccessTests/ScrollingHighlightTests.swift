import Foundation
import Testing
@testable import ChatGPTAccess

private let viewport = CGRect(x: 0, y: -300, width: 600, height: 200)
private let line = Passage(
    message: ChatMessage(id: "reply", role: .assistant, text: "a b c d"),
    runs: [.init(sourceID: "body", range: NSRange(location: 0, length: 7), sourceStart: 0,
                 previousID: nil, isCode: false, isLink: false)]
)

private func speaking(_ offset: Int, in passage: Passage = line) -> SpokenRange {
    SpokenRange(message: passage.message, word: NSRange(location: offset, length: 1),
                sentence: NSRange(location: 0, length: passage.message.text.utf16.count), follow: false)
}

private func box(_ range: NSRange, y: CGFloat, x: CGFloat = 100) -> CGRect {
    CGRect(x: x + CGFloat(range.location) * 10, y: y, width: CGFloat(range.length) * 10, height: 17)
}

@Test func wheelAnimationTracksTheLineWhileTheSpokenWordChanges() {
    // Sanitized vertical displacements from a 60 Hz mouse-wheel burst.
    // Model a one-frame delay in the text geometry, then reverse direction.
    let down: [CGFloat] = [0, 0, 1, 1, 2, 4, 6, 11, 17, 26, 36, 49, 62, 74, 84, 92, 98, 102, 104, 105, 105]
    let positions = down + down.reversed()
    var highlight = ScrollingHighlight()
    var alignment = ScrollAlignment()
    var measuredErrors = [CGFloat]()
    var presentedErrors = [CGFloat]()
    var lastY: CGFloat?
    let interval = 1.0 / 60
    for i in positions.indices.dropFirst() {
        let reading = speaking(i / 4 % 4 * 2)
        let measured = -140 - positions[i - 1]
        let target = -140 - positions[i]
        let phase = ScrollPhase.wheel(timestamp: Double(i) * interval, interval: interval)
        let result = highlight.resolve(reading, in: line, viewport: viewport) { _, range in
            box(range, y: measured)
        }
        guard case .positioned(let words, let lines) = result else {
            Issue.record("Lost highlight during a wheel animation")
            return
        }
        let anchor = CGRect(x: 70, y: measured, width: 70, height: 17)
        let layout = alignment.present(OverlayLayout(viewport: viewport, anchors: ["reply": anchor],
                                                      word: words, sentence: lines), spoken: reading, scroll: phase)
        guard let word = layout.word.first else { Issue.record("Lost the spoken word"); return }
        #expect(layout.sentence.first?.minY == word.minY)
        #expect(layout.anchors["reply"]?.minY == word.minY)
        #expect(word.minX == box(reading.word, y: measured).minX)
        if let lastY {
            if i < down.count { #expect(word.minY <= lastY) }
            else { #expect(word.minY >= lastY) }
        }
        lastY = word.minY
        measuredErrors.append(abs(measured - target))
        presentedErrors.append(abs(word.minY - target))
    }
    #expect(measuredErrors.max() == 13)
    // Reduce total error by at least a quarter without reversing the
    // highlight at the end of either burst.
    #expect(presentedErrors.reduce(0, +) <= measuredErrors.reduce(0, +) * 0.75)
    #expect((presentedErrors.max() ?? 0) < 13)
    #expect(presentedErrors.last == 0)
}

@Test func wheelAnimationKeepsButtonsMovingForwardWhenOneUpdateRepeats() throws {
    // At 60 Hz one stale report between two moving frames must not
    // pull the buttons back, even if the spoken sentence changes there.
    let samples: [CGFloat] = [0, 4, 10, 20, 34, 51, 51, 87, 104, 119, 130, 137, 141, 141, 141]
    for sign: CGFloat in [-1, 1] {
        var alignment = ScrollAlignment()
        var shown: [CGFloat] = []
        let area = CGRect(x: 0, y: -500, width: 600, height: 500)
        for (tick, shift) in samples.enumerated() {
            let anchor = box(NSRange(location: 0, length: 1), y: -250 + sign * shift)
            let phase = ScrollPhase.wheel(timestamp: Double(tick) / 60, interval: 1.0 / 60)
            let nextLine = tick >= 6
            let word = anchor.offsetBy(dx: 30, dy: nextLine ? 23 : 0)
            let reading = SpokenRange(message: line.message, word: NSRange(location: nextLine ? 4 : 0, length: 1),
                                      sentence: NSRange(location: nextLine ? 4 : 0, length: 3), follow: false)
            let layout = OverlayLayout(viewport: area, anchors: ["reply": anchor], word: [word], sentence: [word])
            let result = alignment.present(layout, spoken: reading, scroll: phase)
            let button = try #require(result.anchors["reply"])
            #expect(result.word.first?.minY == button.minY + (nextLine ? 23 : 0))
            shown.append((button.minY + 250) * sign)
        }
        #expect(shown == shown.sorted())
        #expect(shown.last == samples.last)
        #expect(shown[5] > samples[5])
    }
}

@Test func wheelCorrectionResetsAtStopsReversalsAndMissedFrames() {
    var motion = WheelMotion()
    func position(_ y: CGFloat, _ tick: Int) -> CGFloat {
        motion.position(y, scroll: .wheel(timestamp: Double(tick) / 60, interval: 1.0 / 60))
    }
    #expect(position(100, 0) == 100)
    #expect(position(106, 1) == 106)
    let moving = position(112, 2)
    #expect(moving > 112 && moving < 118)
    #expect(position(112, 2) == moving)
    #expect(position(112, 3) == moving)
    #expect(position(112, 4) == 112)
    #expect(position(118, 5) == 118)
    #expect(position(112, 6) == 112)
    #expect(position(106, 8) == 106)
    #expect(position(100, 9) == 100)
    #expect(position(88, 10) == 88)
    #expect(motion.position(76, scroll: .direct) == 76)
    #expect(position(64, 11) == 64)
    #expect(position(62, 12) == 62)
    #expect(position(60, 13) == 60)
    #expect(position(60, 14) == 60)
}

@Test(arguments: [-1, 1]) func wheelCorrectionSettlesWithoutAStepBack(direction: Int) {
    // At the end of a fast wheel burst, the measured steps fell from
    // 11 to 6 to 4 points and stopped. A one-point lead became a bounce.
    let tail: [CGFloat] = [143, 156, 167, 173, 177, 177, 177]
    var motion = WheelMotion()
    let positions = tail.enumerated().map { tick, y in
        let phase = ScrollPhase.wheel(timestamp: Double(tick) / 60, interval: 1.0 / 60)
        return motion.position(y * CGFloat(direction), scroll: phase) * CGFloat(direction)
    }
    #expect(positions == positions.sorted())
    #expect(positions.suffix(3) == tail.suffix(3))
}

@Test func wheelCorrectionKeepsTheSameRowUntilItLeavesAndResetsOnReflow() {
    var alignment = ScrollAlignment()
    func row(_ tick: Int, _ y: CGFloat, other: CGFloat?, x: CGFloat = 100) -> CGFloat? {
        var anchors = ["reply": box(NSRange(location: 0, length: 1), y: y, x: x)]
        if let other { anchors["question"] = box(NSRange(location: 0, length: 1), y: other) }
        let layout = OverlayLayout(viewport: viewport, anchors: anchors, word: [], sentence: [])
        let phase = ScrollPhase.wheel(timestamp: Double(tick) / 60, interval: 1.0 / 60)
        return alignment.present(layout, spoken: nil, scroll: phase).anchors["reply"]?.minY
    }

    // The question starts closest to the center. The reply crosses
    // the center before the question leaves the viewport.
    #expect(row(0, -180, other: -210) == -180)
    #expect(row(1, -190, other: -220) == -190)
    #expect(row(2, -200, other: -230) == -207)
    #expect(row(3, -210, other: nil) == -210)
    #expect(row(4, -220, other: nil) == -220)
    #expect(row(5, -230, other: nil) == -237)
    #expect(row(6, -240, other: nil, x: 120) == -240)
}

@Test func scrollingHighlightUsesOnePositionAsPlaybackAdvancesAndReverses() {
    var highlight = ScrollingHighlight()
    var alignment = ScrollAlignment()
    let positions: [CGFloat] = [-210, -213, -222.5, -263, -295, -309, -311, -340, -306, -282, -207, -108, -88, -210]
    for (tick, y) in positions.enumerated() {
        let spoken = speaking((tick / 2 % 4) * 2)
        var calls = 0
        let result = highlight.resolve(spoken, in: line, viewport: viewport) { _, range in
            calls += 1
            return box(range, y: y)
        }
        guard case .positioned(let words, let lines) = result else {
            Issue.record("Lost the layout at tick \(tick)")
            return
        }
        if tick > 0 { #expect(calls == 1) }
        let visible = box(spoken.word, y: y).intersection(viewport)
        let band = CGRect(x: 100, y: y, width: 70, height: 17).intersection(viewport)
        let layout = alignment.present(OverlayLayout(viewport: viewport, anchors: [:], word: words, sentence: lines),
                                       spoken: spoken, scroll: .direct)
        #expect(layout.word == (visible.height >= 7 ? [visible] : []))
        #expect(layout.sentence == (visible.height >= 7 ? [band] : []))
    }
}

@Test func scrollingHighlightRejectsMixedPositionsAndDoesNotSaveThem() {
    var highlight = ScrollingHighlight()
    let spoken = speaking(4)
    for _ in 0..<2 {
        var moved = false
        let result = highlight.resolve(spoken, in: line, viewport: viewport) { _, range in
            // The chat scrolls just before the third word is measured.
            if range.location == 4 { moved = true }
            return box(range, y: moved ? -206 : -200)
        }
        guard case .movedDuringRead = result else {
            Issue.record("Accepted a single sentence split across two scroll positions")
            return
        }
    }
    let retry = highlight.resolve(spoken, in: line, viewport: viewport) { _, range in box(range, y: -212) }
    guard case .positioned(let words, let lines) = retry else {
        Issue.record("Stable retry did not recover")
        return
    }
    #expect(words == [box(spoken.word, y: -212)])
    #expect(lines == [CGRect(x: 100, y: -212, width: 70, height: 17)])
}

@Test func scrollingHighlightPreservesWrappedSelectionsAndRemeasuresAfterReflow() {
    let selection = Passage(message: ChatMessage(id: "selected", role: .assistant, text: "🌊 b c"), runs: [
        .init(sourceID: "bold", range: NSRange(location: 0, length: 2), sourceStart: 7,
              previousID: nil, isCode: false, isLink: false),
        .init(sourceID: "body", range: NSRange(location: 2, length: 4), sourceStart: 0,
              previousID: "bold", isCode: false, isLink: false)
    ])
    var highlight = ScrollingHighlight()
    var alignment = ScrollAlignment()
    let spoken = speaking(5, in: selection)
    for (y, width, x) in [(-290, 600, 100), (-317, 600, 100), (-220, 500, 100), (-230, 500, 110)] {
        let area = CGRect(x: 0, y: -300, width: width, height: 200)
        let label = CGRect(x: x, y: y, width: 18, height: 17)
        let space = CGRect(x: x + 18, y: y, width: 4, height: 17)
        let body = CGRect(x: x + 22, y: y, width: 14, height: 17)
        let last = CGRect(x: x - 12, y: y + 23, width: width / 10, height: 17)
        let result = highlight.resolve(spoken, in: selection, viewport: area) { id, range in
            if id == "bold" {
                #expect(range == NSRange(location: 7, length: 2))
                return label
            }
            return [space, body, .null, last][range.location..<NSMaxRange(range)].reduce(CGRect.null) { $0.union($1) }
        }
        guard case .positioned(let words, let lines) = result else {
            Issue.record("Selection lost after scrolling or reflow")
            return
        }
        let layout = alignment.present(OverlayLayout(viewport: area, anchors: [:], word: words, sentence: lines),
                                       spoken: spoken, scroll: .direct)
        #expect(layout.word == [last])
        #expect(layout.sentence == (y == -317 ? [last] : [label.union(body), last]))
    }
    let missing = highlight.resolve(spoken, in: selection, viewport: viewport) { _, _ in nil }
    guard case .unavailable = missing else {
        Issue.record("An unavailable source reused stale positions")
        return
    }
}
