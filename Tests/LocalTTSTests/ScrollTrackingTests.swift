import QuartzCore
import Testing
@testable import LocalTTS

/// The word and sentence can agree while the whole panel trails the text.
/// Replay relative positions only, with the text and reader on separate
/// clocks. No desktop, message contents or wall-clock sleeps are involved.
@Test func directMotionIsMeasuredAgainstTheMovingText() {
    // Pixel input can publish a new position within the current frame.
    let down = [0, 1, 4, 10, 18, 30, 43, 55, 66, 75, 82, 88, 92, 95, 97, 98, 99, 99]
    let positions = down + down.reversed()
    let period = 1.0 / 60
    // Model renderer updates arriving at different times within each
    // refresh. Some arrive too late, even for the delayed sample.
    let updatesMS = [9.5, 8, 11.5, 12, 8.5, 13, 11.8, 9, 12.2]
    func errors(sampling: (Double, Double) -> Double) -> [Int] {
        var panel = positions[0]
        return positions.indices.dropFirst().map { index in
            let start = Double(index) * period
            let refresh = start + period
            let available = start + updatesMS[index % updatesMS.count] / 1000
            let read = sampling(start, refresh)
            let measured = read >= available ? positions[index] : positions[index - 1]
            // A read finishing after refresh leaves the previous panel up.
            if read + 0.004 <= refresh { panel = measured }
            return abs(positions[index] - panel)
        }
    }

    let early = errors { start, _ in start }
    let twoThirds = errors { start, end in start + (end - start) * 2 / 3 }
    let scheduled = errors { ScrollTracking.sampleTime(timestamp: $0, targetTimestamp: $1) }
    let tooLate = errors { _, refresh in refresh }
    #expect(early.max() == 13)
    #expect(tooLate.max() == down.last)
    #expect(scheduled.reduce(0, +) < early.reduce(0, +) / 4)
    #expect(scheduled.reduce(0, +) < twoThirds.reduce(0, +) / 2)
    #expect(scheduled.last == 0)
}

@Test(arguments: [60, 90, 120, 144, 240])
func scrollSampleLeavesTimeForThePanelToReachTheDisplay(hz: Int) {
    let start = 100.0
    let deadline = start + 1 / Double(hz)
    for lines in [true, false] {
        let sample = ScrollTracking.sampleTime(timestamp: start, targetTimestamp: deadline, lines: lines)
        #expect(sample >= start)
        #expect(sample + 0.004 <= deadline)
        if hz <= 120 { #expect(sample >= (start + deadline) / 2 - 0.000001) }
    }
}
