import Foundation

/// A mouse notch starts an animation in ChatGPT. Its size says nothing
/// about the displacement on the next refresh. Track the measured line
/// in points per display frame, independently of which word is speaking.
struct WheelMotion {
    private var frameTime: TimeInterval?
    private var measuredY: CGFloat = 0
    private var step: CGFloat = 0
    private var correction: CGFloat = 0

    mutating func position(_ y: CGFloat, scroll: ScrollPhase) -> CGFloat {
        guard case let .wheel(time, interval) = scroll else {
            self = WheelMotion()
            return y
        }
        // The layout reader can retry within a frame.
        if frameTime == time && measuredY == y { return y + correction }
        let elapsed = time - (frameTime ?? time)
        let movement = y - measuredY
        defer {
            frameTime = time
            measuredY = y
        }
        guard interval > 0, elapsed > interval * 0.5, elapsed < interval * 1.5,
              movement * step >= 0 else {
            step = 0
            correction = 0
            return y
        }
        // Chromium can repeat a position for one refresh while the next
        // update is in flight. Hold the last presentation once instead of
        // stepping backward, then settle if the position repeats again.
        if movement == 0 {
            if step == 0 { correction = 0 }
            step = 0
            return y + correction
        }

        // A doubled step can mean two renderer updates arrived together.
        // Only compensate the consistent part of consecutive steps.
        // During deceleration a four-point step can be the final one.
        // Leading it makes every overlay move backwards at rest.
        let steady = min(abs(step), abs(movement)) - abs(movement - step)
        let reserve: CGFloat = abs(movement) < abs(step) ? 4 : 2
        let lead = max(0, min(12, abs(movement) - reserve, steady * 0.75)).rounded(.down)
        correction = movement > 0 ? lead : -lead
        step = movement
        return y + correction
    }
}
