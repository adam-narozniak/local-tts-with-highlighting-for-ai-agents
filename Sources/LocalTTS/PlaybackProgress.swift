import Foundation

/// Elapsed and total both describe the passage at the currently selected rate.
/// Waiting for synthesis, streaming or a paused player never advances the clock.
struct PlaybackProgress: Equatable {
    let elapsedSeconds: Double
    let totalSeconds: Double
    let currentWords: Int
    let totalWords: Int

    var elapsedText: String { Self.timestamp(elapsedSeconds) }
    var totalText: String { Self.timestamp(totalSeconds) }
    var timeText: String { "\(elapsedText) / \(totalText)" }
    var wordText: String { "\(currentWords) / \(totalWords) words" }

    private static func timestamp(_ seconds: Double) -> String {
        let rounded = Int(seconds.rounded())
        if rounded >= 3600 {
            return String(format: "%d:%02d:%02d", rounded / 3600, rounded / 60 % 60, rounded % 60)
        }
        return String(format: "%d:%02d", rounded / 60, rounded % 60)
    }
}

/// Keep measured audio in 1× seconds. Estimate only the unseen part using
/// the web player's default 175 words per minute. A seek outside the current
/// clip has no audio clock for the skipped text, so estimate that prefix too.
struct PlaybackTimeline {
    private static let secondsPerWord = 60.0 / 175
    private var words: [NSRange] = []
    private var currentWords = 0
    private var completedWords = 0
    private var completedSeconds = 0.0
    private var clip: (duration: Double, throughWord: Int)?
    private var systemStarted: TimeInterval?
    private var systemPlayed = 0.0

    mutating func update(words: [NSRange]) {
        self.words = words
    }

    mutating func seek(to offset: Int) {
        completedWords = count(before: offset)
        currentWords = completedWords
        completedSeconds = Double(completedWords) * Self.secondsPerWord
        resetClip()
    }

    mutating func beginClip(_ range: NSRange, duration: Double) {
        clip = (duration, count(before: NSMaxRange(range)))
    }

    mutating func markWord(_ range: NSRange) {
        currentWords = count(before: NSMaxRange(range))
    }

    // AVSpeechSynthesizer supplies ranges, but no clock or audio duration.
    // Count only intervals between the first word, resumes, pauses and finish.
    mutating func startSystem(at now: TimeInterval) {
        if systemStarted == nil { systemStarted = now }
    }

    mutating func pauseSystem(at now: TimeInterval) {
        if let systemStarted { systemPlayed += now - systemStarted }
        systemStarted = nil
    }

    mutating func complete(_ range: NSRange, rate: Double, now: TimeInterval) {
        pauseSystem(at: now)
        completedSeconds += clip?.duration ?? systemPlayed * rate
        completedWords = count(before: NSMaxRange(range))
        currentWords = completedWords
        resetClip()
    }

    func progress(audioTime: Double, rate: Double, now: TimeInterval) -> PlaybackProgress {
        let systemTime = systemPlayed + (systemStarted.map { now - $0 } ?? 0)
        let position = clip.map { min($0.duration, audioTime) } ?? systemTime * rate
        let elapsed = completedSeconds + position
        let seconds = completedSeconds + (clip?.duration ?? 0)
        let pending = words.count - (clip?.throughWord ?? completedWords)
        let estimatedTotal = seconds + Double(pending) * Self.secondsPerWord
        return PlaybackProgress(elapsedSeconds: elapsed / rate, totalSeconds: max(estimatedTotal, elapsed) / rate,
                                currentWords: currentWords, totalWords: words.count)
    }

    private mutating func resetClip() {
        clip = nil
        systemStarted = nil
        systemPlayed = 0
    }

    private func count(before offset: Int) -> Int {
        var low = 0, high = words.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(words[mid]) <= offset { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
