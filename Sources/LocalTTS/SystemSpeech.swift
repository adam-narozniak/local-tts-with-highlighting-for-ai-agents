import AVFAudio
import Foundation

/// Speaks one passage at a time. Word offsets are UTF-16 ranges in the exact
/// string passed to play, including any punctuation reported by the voice.
@MainActor
final class SystemSpeech {
    // Above this point the native rate curve varies sharply between voices.
    static let directSpeedLimit = 2.0
    private let synthesizer = AVSpeechSynthesizer()
    private let volume: Float
    private var current: SpeechRequest?

    init(volume: Float = 1) {
        self.volume = volume
    }

    /// Enumerating every system voice blocks for tens of milliseconds.
    /// Snapshot once at launch and recheck availability when playing.
    static let voices: [AVSpeechSynthesisVoice] = {
        func sortKey(_ voice: AVSpeechSynthesisVoice) -> (Int, String, String, Int) {
            let priority = voice.language == "en-US" ? 0 : (voice.language.hasPrefix("en-") ? 1 : 2)
            return (priority, voice.language, voice.name, -voice.quality.rawValue)
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.identifier.hasPrefix("com.apple.") && $0.voiceTraits.isEmpty }
            .sorted { sortKey($0) < sortKey($1) }
    }()

    private func utterance(_ text: String, voiceID: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        let selected = Self.voices.first { $0.identifier == voiceID }
        utterance.voice = selected.flatMap { AVSpeechSynthesisVoice(identifier: $0.identifier) }
            ?? AVSpeechSynthesisVoice(language: "en-US")
        return utterance
    }

    /// Render at the voice's ordinary pace so the audio player can scale
    /// sound, highlighting and seeking together, even for very fast speech.
    func render(_ text: String, voiceID: String, completion: @escaping (SpeechAudio?) -> Void) {
        stop()
        guard !text.isEmpty else { completion(nil); return }
        let utterance = utterance(text, voiceID: voiceID)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        let clip = SystemSpeechClip()
        let request = SpeechRequest(utterance, recording: clip, onFinish: { [weak self] in
            self?.current = nil
            completion(clip.finish())
        })
        current = request
        synthesizer.delegate = request
        synthesizer.write(utterance) { @Sendable buffer in clip.append(buffer) }
    }

    func play(
        _ text: String, voiceID: String, speed: Double,
        onWord: @escaping (NSRange) -> Void, onFinish: @escaping () -> Void
    ) {
        stop()
        guard !text.isEmpty else {
            onFinish()
            return
        }

        let utterance = utterance(text, voiceID: voiceID)
        utterance.rate = Self.rate(for: min(speed, Self.directSpeedLimit))
        utterance.volume = volume

        let request = SpeechRequest(utterance, onWord: onWord, onFinish: { [weak self] in
            self?.current = nil
            onFinish()
        })
        current = request
        synthesizer.delegate = request
        synthesizer.speak(utterance)
    }

    func pause() {
        synthesizer.pauseSpeaking(at: .immediate)
    }

    func resume() {
        synthesizer.continueSpeaking()
    }

    func stop() {
        current?.cancel()
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    // Speech rates are not linear multipliers. On the built-in US voice,
    // 0.1, 0.5 and 0.68 yield roughly 0.6×, 1× and 2× normal speed.
    static func rate(for speed: Double) -> Float {
        let delta = speed.isFinite ? Float(speed - 1) : 0
        let rate = AVSpeechUtteranceDefaultSpeechRate + delta * (delta < 0 ? 1 : 0.18)
        return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
    }
}

/// A stopped utterance can still deliver didFinish, even to the next delegate.
/// Check identity before crossing threads and invalidate pending events on stop.
@MainActor
private final class SpeechRequest: NSObject, AVSpeechSynthesizerDelegate {
    private nonisolated let id: ObjectIdentifier
    private nonisolated let recording: SystemSpeechClip?
    private var onWord: ((NSRange) -> Void)?
    private var onFinish: (() -> Void)?

    init(_ utterance: AVSpeechUtterance, recording: SystemSpeechClip? = nil,
         onWord: ((NSRange) -> Void)? = nil, onFinish: @escaping () -> Void) {
        id = ObjectIdentifier(utterance)
        self.recording = recording
        self.onWord = onWord
        self.onFinish = onFinish
    }

    func cancel() {
        onWord = nil
        onFinish = nil
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString range: NSRange,
        utterance: AVSpeechUtterance
    ) {
        guard id == ObjectIdentifier(utterance), range.length > 0 else { return }
        if let recording {
            recording.mark(range)
            return
        }
        DispatchQueue.main.async { [weak self] in self?.onWord?(range) }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
    ) {
        guard id == ObjectIdentifier(utterance) else { return }
        DispatchQueue.main.async { [weak self] in
            let finish = self?.onFinish
            self?.cancel()
            finish?()
        }
    }
}
