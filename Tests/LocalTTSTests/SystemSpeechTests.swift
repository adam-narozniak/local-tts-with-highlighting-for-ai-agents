import AVFAudio
import Foundation
import Testing
@testable import LocalTTS

@Test func renderedMacVoiceKeepsWordOffsetsOnTheOriginalSampleClock() throws {
    let clip = SystemSpeechClip()
    let sampleRate = 16_000.0
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4000))
    buffer.frameLength = 4000
    let samples = try #require(buffer.floatChannelData)
    samples.pointee.update(repeating: 0, count: Int(buffer.frameLength))
    clip.mark(NSRange(location: 0, length: 3))
    clip.append(buffer)
    clip.mark(NSRange(location: 7, length: 3))
    clip.append(buffer)
    let result = try #require(clip.finish())
    let player = try AVAudioPlayer(data: result.audio)
    #expect(player.duration == 0.5)
    #expect(result.words.map(\.location) == [0, 7])
    #expect(result.words.map(\.start) == [0, 0.25])

    let untimed = SystemSpeechClip()
    untimed.append(buffer)
    #expect(untimed.finish() == nil)
}

@MainActor @Test func systemSpeechRates() {
    #expect(SystemSpeech.rate(for: 1) == AVSpeechUtteranceDefaultSpeechRate)
    #expect(SystemSpeech.rate(for: .nan) == AVSpeechUtteranceDefaultSpeechRate)
    #expect(SystemSpeech.rate(for: -1) == AVSpeechUtteranceMinimumSpeechRate)
    #expect(SystemSpeech.rate(for: 100) == AVSpeechUtteranceMaximumSpeechRate)
    let rates = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5].map { SystemSpeech.rate(for: $0) }
    #expect(zip(rates, rates.dropFirst()).allSatisfy { $0 < $1 })
}

// Opt in on a Mac with a working audio device. Only these utterances are muted.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_SPEECH_TEST"] == "1"))
func systemSpeechRestartsWithoutStaleCallbacks() async throws {
    let speech = SystemSpeech(volume: 0)
    defer { speech.stop() }
    let text = "One 🎧 two"
    var stale = false, finishes = 0
    var words = [NSRange]()
    speech.play("Skip these words", voiceID: "", speed: 1,
                onWord: { _ in stale = true }, onFinish: { stale = true })
    speech.play(text, voiceID: "", speed: 1.5,
                onWord: { words.append($0) }, onFinish: { finishes += 1 })

    let deadline = ContinuousClock.now + .seconds(10)
    while finishes == 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(!stale)
    #expect(finishes == 1)
    #expect(words.first?.location == 0)
    #expect(words.last == (text as NSString).range(of: "two"))
}
