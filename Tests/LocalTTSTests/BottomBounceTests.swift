import AppKit
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

private let viewport = CGRect(x: 30, y: -990, width: 900, height: 660)
private let area = CGRect(x: 30, y: -1040, width: 900, height: 790)

@Test func bottomBounceRequiresAnUnclippedTranscriptEndAndAComposer() {
    func distance(_ y: CGFloat) -> CGFloat? {
        let content = CGRect(x: 90, y: area.minY, width: 740, height: y - area.minY)
        return OverlayLayout.pointsToBottom(content: content, viewport: viewport, scrollArea: area)
    }
    #expect(distance(viewport.maxY + 1) == 0)
    #expect(distance(viewport.maxY - 1) == 0)
    #expect(distance(viewport.maxY + 48) == 48)
    #expect(distance(viewport.maxY - 45) == nil)
    #expect(distance(area.maxY) == nil)
    #expect(OverlayLayout.pointsToBottom(content: nil, viewport: viewport, scrollArea: area) == nil)
    #expect(OverlayLayout.pointsToBottom(content: area, viewport: area, scrollArea: area) == nil)
}

@Test func bottomBounceKeepsAStationaryPullUntilReleaseAndSettles() {
    var bounce = BottomBounce()
    bounce.measure(pointsToBottom: 0)
    bounce.observe(deltaY: -8, phase: .began, momentum: [], time: 0)
    #expect(bounce.offset(at: 0) == 0)
    for i in 1...8 {
        bounce.observe(deltaY: -59, phase: .changed, momentum: [], time: Double(i) / 60)
        bounce.measure(pointsToBottom: 0)
    }
    #expect(bounce.offset(at: 1.5) == -24)
    bounce.observe(deltaY: 0, phase: .ended, momentum: [], time: 1.5)
    #expect(bounce.offset(at: 1.6) == -7)
    #expect(bounce.offset(at: 1.75) == -1)
    #expect(bounce.offset(at: 1.9) == 0)
    bounce.observe(deltaY: -40, phase: .began, momentum: [], time: 2)
    #expect(bounce.offset(at: 2) == -2)
    #expect(bounce.offset(at: 4.5) == 0)
    bounce.observe(deltaY: 0, phase: .ended, momentum: [], time: 4.5)
    #expect(bounce.offset(at: 4.6) == 0)
}

@Test func bottomBounceUnwindsWhenScrollingBackIntoTheChat() throws {
    var bounce = BottomBounce()
    var alignment = ScrollAlignment()
    bounce.measure(pointsToBottom: 0)
    bounce.observe(deltaY: -460, phase: .began, momentum: [], time: 0)
    // Relative positions from a recorded reversal. The document advances
    // under the remaining stretch before normal scrolling resumes.
    for (delta, textY): (CGFloat, CGFloat) in [(0, -23), (5, -18), (17, -1), (40, 39)] {
        bounce.observe(deltaY: delta, phase: .changed, momentum: [], time: 0.1)
        let line = CGRect(x: 100, y: -600 + delta, width: 100, height: 18)
        let raw = OverlayLayout(viewport: viewport, anchors: ["reply": line], word: [line], sentence: [line],
                                pointsToBottom: delta)
        let phase = ScrollPhase.bounce(offsetY: bounce.offset(at: 0.1))
        let result = alignment.present(raw, spoken: nil, scroll: phase)
        let row = try #require(result.anchors["reply"])
        #expect(row.minY == -600 + textY)
        #expect(result.word == [row] && result.sentence == [row])
        bounce.measure(pointsToBottom: delta)
    }
    #expect(bounce.offset(at: 0.2) == 0)
}

@Test func bottomBounceDoesNotMoveOrdinaryOrUnverifiedScrolls() {
    var bounce = BottomBounce()
    var alignment = ScrollAlignment()
    let line = CGRect(x: 100, y: -600, width: 100, height: 18)
    for distance: CGFloat? in [nil, 110, 75, 35] {
        bounce.measure(pointsToBottom: distance)
        bounce.observe(deltaY: -20, phase: .changed, momentum: [], time: 1)
        #expect(bounce.offset(at: 1) == 0)
        let raw = OverlayLayout(viewport: viewport, anchors: ["row": line], word: [line], sentence: [line],
                                pointsToBottom: distance)
        let result = alignment.present(raw, spoken: nil, scroll: .bounce(offsetY: -14))
        #expect(result.word == [line])
        #expect(result.anchors["row"] == line)
    }
    // A discrete wheel must not predict a step past the bottom either.
    for i in 0...4 {
        let distance = CGFloat(max(0, 20 - 10 * i))
        let rect = line.offsetBy(dx: 0, dy: distance)
        let raw = OverlayLayout(viewport: viewport, anchors: ["row": rect], word: [rect], sentence: [rect],
                                pointsToBottom: distance)
        let phase = ScrollPhase.wheel(timestamp: Double(i) / 60, interval: 1.0 / 60)
        #expect(alignment.present(raw, spoken: nil, scroll: phase).word == [rect])
    }
}

@Test @MainActor func bottomBounceAcceptsZeroDeltaGestureBoundariesAfterIdle() async throws {
    _ = NSApplication.shared
    let tracking = ScrollTracking()
    defer { tracking.stop() }
    tracking.track(viewport, pointsToBottom: 0) {}
    func wheel(_ phase: Int64, _ dy: Int32) throws {
        let raw = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                       wheel1: dy, wheel2: 0, wheel3: 0))
        raw.timestamp = DispatchTime.now().uptimeNanoseconds
        raw.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        let event = try #require(NSEvent(cgEvent: raw))
        tracking.wheel(event)
    }
    for _ in 0..<2 {
        try wheel(1, 0)
        #expect(tracking.isTracking)
        try wheel(2, -80)
        #expect(tracking.phase == .bounce(offsetY: -4))
        try wheel(4, 0)
        try await Task.sleep(for: .milliseconds(350))
        #expect(!tracking.isTracking)
    }
}
