import AppKit
import Testing
@testable import LocalTTS

// A window number outside this process, as for the real chat host.
// Inspect AppKit's interpretation without posting anything to the desktop.
private let chatWindow = 1_234_567

@Test(arguments: [CGPoint.zero, CGPoint(x: 350, y: 33), CGPoint(x: -1600, y: 82), CGPoint(x: 40, y: -1020)])
@MainActor func buttonScrollTargetsTheSameSpotInTheChatWindow(origin: CGPoint) throws {
    let original = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                        wheel1: -1, wheel2: 0, wheel3: 0))
    let pointer = CGPoint(x: origin.x + 17, y: origin.y + 110)
    original.location = pointer
    let wheel = try #require(ScrollTracking.forwardedWheel(original, toWindow: chatWindow, origin: origin))
    let event = try #require(NSEvent(cgEvent: wheel))
    #expect(event.type == .scrollWheel)
    #expect(event.windowNumber == chatWindow)
    #expect(original.location == pointer)
    #expect(wheel.location == CGPoint(x: 17, y: 110))
}

@Test(arguments: [-1.94, -0.46, 0.1, 0.73])
@MainActor func buttonScrollPreservesMouseNotches(lines: Double) throws {
    let original = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                        wheel1: lines < 0 ? -1 : 1, wheel2: 1, wheel3: 0))
    let point = CGPoint(x: 663, y: -516)
    original.location = point
    original.flags = [.maskAlternate]
    original.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: lines)
    original.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64((lines * 10).rounded()))
    original.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0.25)
    original.setDoubleValueField(.scrollWheelEventRawDeltaAxis1, value: lines / 3)
    original.setDoubleValueField(.scrollWheelEventAcceleratedDeltaAxis1, value: lines * 10)
    original.setIntegerValueField(.scrollWheelEventScrollCount, value: 4)

    let wheel = try #require(ScrollTracking.forwardedWheel(original, toWindow: chatWindow, origin: .zero))
    let direct = try #require(NSEvent(cgEvent: original))
    let forwarded = try #require(NSEvent(cgEvent: wheel))
    #expect(!forwarded.hasPreciseScrollingDeltas)
    #expect(forwarded.scrollingDeltaY == direct.scrollingDeltaY)
    #expect(forwarded.scrollingDeltaX == direct.scrollingDeltaX)
    #expect(forwarded.modifierFlags == direct.modifierFlags)
    #expect(forwarded.timestamp == direct.timestamp)
    for field: CGEventField in [.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
                                .scrollWheelEventRawDeltaAxis1, .scrollWheelEventAcceleratedDeltaAxis1,
                                .scrollWheelEventScrollCount] {
        #expect(wheel.getDoubleValueField(field) == original.getDoubleValueField(field))
    }
    #expect(original.location == point)
    #expect(wheel.location == point)
    let returned = try #require(forwarded.cgEvent)
    #expect(ScrollTracking.forwardedWheel(returned, toWindow: chatWindow, origin: .zero) == nil)
}

@Test @MainActor func buttonScrollPreservesPixelMotionAndGestureBoundaries() throws {
    let phases: [(Int64, Int64, Int32)] = [(1, 0, 0), (2, 0, -7), (4, 0, 0),
                                            (0, 1, -6), (0, 2, -3), (0, 3, 0)]
    for (phase, momentum, delta) in phases {
        let original = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                            wheel1: delta, wheel2: -delta, wheel3: 0))
        original.location = CGPoint(x: 780.25, y: -620.5)
        original.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        original.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        let origin = CGPoint(x: -200, y: -800)
        let wheel = try #require(ScrollTracking.forwardedWheel(original, toWindow: chatWindow, origin: origin))
        let direct = try #require(NSEvent(cgEvent: original))
        let forwarded = try #require(NSEvent(cgEvent: wheel))
        #expect(forwarded.hasPreciseScrollingDeltas)
        #expect(forwarded.scrollingDeltaY == direct.scrollingDeltaY)
        #expect(forwarded.scrollingDeltaX == direct.scrollingDeltaX)
        #expect(forwarded.phase == direct.phase)
        #expect(forwarded.momentumPhase == direct.momentumPhase)
        #expect(forwarded.windowNumber == chatWindow)
        #expect(wheel.location == CGPoint(x: 980.25, y: 179.5))
    }
}
