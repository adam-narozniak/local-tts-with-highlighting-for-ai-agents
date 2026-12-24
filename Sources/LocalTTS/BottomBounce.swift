import AppKit

/// Accessibility exposes the distance to the composer, but the renderer
/// can stretch the transcript beyond that boundary without moving the
/// document. Track the unused part of a precise gesture in screen points
/// (negative upwards). Times are monotonic seconds, velocities points/s.
struct BottomBounce {
    private var remaining: CGFloat?
    private var pull: CGFloat = 0
    private var lastMove: TimeInterval?
    private var velocity: CGFloat = 0
    private var released: TimeInterval?
    private var reversing = false
    private var awaitingEdge = false

    mutating func measure(pointsToBottom distance: CGFloat?) {
        // An edge-crossing delta can arrive during an older position read.
        // Allow one refresh to confirm it. ScrollAlignment never shows a
        // new stretch until the measured end actually meets the composer.
        if awaitingEdge, let distance, distance > 0 {
            awaitingEdge = false
            return
        }
        awaitingEdge = false
        remaining = distance
        if let distance, distance > 0, reversing {
            // On reversal Chromium first uses the new scroll distance to
            // unwind the painted stretch, then resumes ordinary scrolling.
            pull = min(0, pull + distance * Self.stiffness)
            reversing = false
            if pull < 0 { remaining = 0; return }
        }
        if distance != 0 {
            pull = 0
            released = nil
            reversing = false
        }
    }

    mutating func observe(deltaY: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase,
                          time: TimeInterval) {
        if phase.contains(.began) || time - (lastMove ?? time) >= Self.holdTimeout {
            // A second drag can catch the transcript on its way back.
            let held = offset(at: time)
            self = BottomBounce(remaining: remaining, pull: held * Self.stiffness)
        }
        // Once the spring has taken over, subsequent momentum deltas
        // belong to the same fling. They cannot start another bounce.
        guard released == nil else { return }
        if deltaY != 0 {
            let interval = time - (lastMove ?? time)
            // AppKit can deliver the first momentum delta at exactly the
            // same time as the final finger movement. Retain its velocity.
            if !momentum.contains(.began) {
                let speed = (0.001..<0.1).contains(interval) ? deltaY / interval : 0
                // Coalesced events can otherwise produce a screen-sized jump.
                velocity = min(12_000, max(-12_000, speed))
            }
            lastMove = time
            reversing = deltaY > 0 && pull < 0
            if let remaining, !reversing {
                let distance = remaining + deltaY
                awaitingEdge = remaining > 0 && distance < 0
                pull = min(0, pull + distance)
                self.remaining = max(0, distance)
            }
        }
        if !phase.intersection([.ended, .cancelled]).isEmpty || !momentum.isEmpty {
            if time - (lastMove ?? time) >= 0.1 { velocity = 0 }
            if pull <= -Self.stiffness / 2 { released = time }
            else { pull = 0 }
        }
    }

    // Chromium's exponential overscroll controller for macOS. Match the
    // renderer's whole-point rounding and the decay after release.
    private static let stiffness: CGFloat = 20
    private static let holdTimeout: TimeInterval = 2

    func offset(at time: TimeInterval) -> CGFloat {
        let start = (pull / Self.stiffness).rounded()
        guard start != 0 else { return 0 }
        guard let released else {
            // A cancelled gesture can lose its final event on a window switch.
            return time - (lastMove ?? time) < Self.holdTimeout ? start : 0
        }
        let seconds = max(0, time - released)
        return min(0, ((start + velocity * 0.31 * seconds) * exp(-12.5 * seconds)).rounded())
    }
}
