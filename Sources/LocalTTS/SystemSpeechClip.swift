import AVFAudio
import Foundation
import Synchronization

/// One in-memory utterance. Record each delegate word at the current PCM
/// frame, before hopping to the main actor. The separate marker callback
/// can be empty even when the voice supplies word ranges.
final class SystemSpeechClip: Sendable {
    private struct Samples {
        var pcm = Data()
        var sampleRate: Double?
        var words = [(range: NSRange, frame: Int)]()
        var supported = true
    }

    private let samples = Mutex(Samples())

    func mark(_ range: NSRange) {
        samples.withLock { state in
            state.words.append((range, state.pcm.count / MemoryLayout<Float>.size))
        }
    }

    func append(_ buffer: AVAudioBuffer) {
        guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { return }
        samples.withLock { state in
            let rate = buffer.format.sampleRate
            guard buffer.format.channelCount == 1, let channel = buffer.floatChannelData,
                  state.sampleRate == nil || state.sampleRate == rate else {
                state.supported = false
                return
            }
            state.sampleRate = rate
            state.pcm.append(UnsafeBufferPointer(start: channel.pointee, count: Int(buffer.frameLength)))
        }
    }

    func finish() -> SpeechAudio? {
        samples.withLock { state in
            guard state.supported, let rate = state.sampleRate, rate > 0,
                  !state.pcm.isEmpty, !state.words.isEmpty else { return nil }
            let words = state.words.map { range, frame in
                SpeechAudio.Word(location: range.location, length: range.length,
                                 start: Double(frame) / rate, highlightStart: nil)
            }
            return SpeechAudio(audio: Self.wave(state.pcm, sampleRate: UInt32(rate)), words: words)
        }
    }

    // AVAudioPlayer accepts a WAV in memory. Keep the original mono Float32
    // samples and sample rate so no conversion or temporary file is needed.
    private static func wave(_ pcm: Data, sampleRate: UInt32) -> Data {
        var data = Data("RIFF".utf8)
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        write(UInt32(36 + pcm.count))
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(3)) // IEEE float
        write(UInt16(1)) // mono
        write(sampleRate)
        write(sampleRate * 4)
        write(UInt16(4))
        write(UInt16(32))
        data.append(contentsOf: "data".utf8)
        write(UInt32(pcm.count))
        data.append(pcm)
        return data
    }
}
