import AVFAudio
import Observation
import ReaderCore
import Foundation

@MainActor @Observable
final class Player {
    static let speedRange = 0.6...5.0
    enum State { case idle, preparing, speaking, paused, waiting, finished }
    private(set) var state: State = .idle
    private(set) var reading = Reading([], policy: .read)
    private(set) var word: NSRange?
    private(set) var problem: String?
    private(set) var progress = PlaybackProgress(elapsedSeconds: 0, totalSeconds: 0, currentWords: 0, totalWords: 0)
    @ObservationIgnored private var timeline = PlaybackTimeline()
    var onPosition: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var rate: Double {
        didSet {
            defaults.set(rate, forKey: "rate")
            if let sound { sound.rate = Float(rate) }
            else if state == .speaking || state == .paused { restart() }
            publishProgress()
        }
    }
    var voice: String {
        didSet {
            defaults.set(voice, forKey: "voice")
            if active { restart() }
        }
    }
    // Apply at the next clip boundary without interrupting the current audio.
    var shortPauses: Bool {
        didSet { defaults.set(shortPauses, forKey: "shortPauses") }
    }
    var usesKokoro: Bool { voices.contains { $0.id == voice } }
    var active: Bool { state != .idle && state != .finished }
    var playing: Bool { active && state != .paused }
    var sentence: NSRange? { word.flatMap { reading.sentence(at: $0.location) } }
    var fraction: Double {
        if state == .finished { return 1 }
        return Double(word?.location ?? 0) / Double(max(1, reading.text.utf16.count))
    }
    private let defaults: UserDefaults
    private let system: SystemSpeech
    private let kokoro: Kokoro
    let voices: [Voice]
    private let volume: Float
    private(set) var streaming = false
    private var cursor = 0
    private var sound: AVAudioPlayer?
    private var clip: (range: NSRange, words: [SpeechAudio.Word])?
    private var nextWord = 0
    private var synthesis: Task<Void, Never>?
    private var preload: Task<Void, Never>?
    private var clock: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, volume: Float = 1, directory: URL = Voice.directory) {
        kokoro = Kokoro(directory: directory)
        voices = Voice.catalog(in: directory)
        self.defaults = defaults
        self.volume = volume
        system = SystemSpeech(volume: volume)
        let stored = defaults.string(forKey: "voice") ?? "af_heart"
        voice = voices.contains(where: { $0.id == stored }) || stored.hasPrefix("com.apple.") ? stored : ""
        shortPauses = defaults.bool(forKey: "shortPauses")
        let speed = defaults.double(forKey: "rate")
        rate = Self.speedRange.contains(speed) ? speed : 1
    }

    func load(_ reading: Reading, streaming: Bool = false) {
        stop()
        self.reading = reading
        timeline.update(words: reading.words)
        publishProgress()
        self.streaming = streaming
    }

    func remapSources(from candidate: Reading) -> Bool {
        reading.remapSources(from: candidate)
    }

    func endStream() {
        streaming = false
        if state == .waiting { playNext() }
    }

    /// Reject changes to the spoken prefix without changing the stream
    /// or its clock. A later capture may restore missing formatting.
    @discardableResult
    func extend(_ updated: Reading, streaming: Bool) -> Bool {
        guard updated.text.utf16.starts(with: reading.text.utf16) else { return false }
        self.streaming = streaming
        reading = updated
        timeline.update(words: reading.words)
        publishProgress()
        if state == .waiting { playNext() }
        return true
    }

    func toggle() {
        switch state {
        case .idle, .finished:
            cursor = 0
            timeline.seek(to: 0)
            publishProgress()
            playNext()
        case .speaking:
            if let sound { sound.pause() } else {
                system.pause()
                timeline.pauseSystem(at: ProcessInfo.processInfo.systemUptime)
            }
            state = .paused
            publishProgress()
        case .paused:
            if let sound { sound.play(); state = .speaking }
            else if usingSystemVoice {
                timeline.startSystem(at: ProcessInfo.processInfo.systemUptime)
                system.resume()
                state = .speaking
            } else { playNext() }
        case .preparing, .waiting:
            cancelAudio()
            state = .paused
        }
    }

    private var usingSystemVoice = false

    func stop() {
        cancelAudio()
        streaming = false
        state = .idle
        cursor = 0
        timeline.seek(to: 0)
        publishProgress()
        problem = nil
        setWord(nil)
    }

    func seek(to offset: Int) {
        guard let target = reading.word(at: max(0, offset)) else { return }
        if let clip, let sound, NSLocationInRange(target.location, clip.range),
           let index = clip.words.firstIndex(where: { NSLocationInRange(clip.range.location + $0.location, target) }) {
            sound.currentTime = clip.words[index].start
            nextWord = index
            setWord(target)
            return
        }
        let paused = state == .paused
        cancelAudio()
        cursor = target.location
        timeline.seek(to: cursor)
        setWord(target)
        if !paused { playNext() }
    }

    func jump(_ delta: Int) {
        seek(to: reading.jump(from: word?.location ?? cursor, by: delta))
    }

    private func restart() {
        let offset = word?.location ?? cursor
        cancelAudio()
        seek(to: offset)
    }

    private func playNext() {
        cancelAudio()
        problem = nil
        guard let chunk = reading.nextChunk(from: cursor) else {
            state = streaming ? .waiting : .finished
            if !streaming { setWord(nil) }
            return
        }
        let input = reading.text as NSString
        let text = input.substring(with: chunk)
        if streaming, NSMaxRange(chunk) == input.length,
           !".!?。！？".contains(text.last ?? " "), chunk.length < 240 {
            state = .waiting
            return
        }
        if usesKokoro {
            state = .preparing
            synthesis = Task { [weak self, kokoro, voice, shortPauses] in
                do {
                    let result = try await kokoro.render(text, voice: voice, shortPauses: shortPauses)
                    guard !Task.isCancelled, let self else { return }
                    guard let clip = result.clip else {
                        advance(past: chunk)
                        return
                    }
                    try play(clip, chunk: chunk)
                    if let next = reading.nextChunk(from: NSMaxRange(chunk)) {
                        let sentence = (reading.text as NSString).substring(with: next)
                        preload = Task {
                            _ = try? await kokoro.render(sentence, voice: voice, shortPauses: shortPauses)
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.stop()
                    self?.problem = "Kokoro couldn’t play this passage. Try a Mac voice."
                    if let problem = self?.problem { self?.onFailure?(problem) }
                }
            }
        } else if rate > SystemSpeech.directSpeedLimit {
            state = .preparing
            system.render(text, voiceID: voice) { [weak self] result in
                guard let self else { return }
                if let result, (try? play(result, chunk: chunk)) != nil { return }
                // Some voices can speak a passage without supplying timed audio.
                speakDirectly(text, chunk: chunk)
            }
        } else {
            speakDirectly(text, chunk: chunk)
        }
    }

    private func speakDirectly(_ text: String, chunk: NSRange) {
        state = .speaking
        usingSystemVoice = true
        clock = Task { [weak self] in
            while !Task.isCancelled, let self {
                if state == .speaking { publishProgress(onTick: true) }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        system.play(text, voiceID: voice, speed: rate) { [weak self] range in
            self?.position(in: chunk, offset: range.location)
        } onFinish: { [weak self] in
            self?.advance(past: chunk)
        }
    }

    private func play(_ result: SpeechAudio, chunk: NSRange) throws {
        let audio = try AVAudioPlayer(data: result.audio)
        audio.enableRate = true
        audio.rate = Float(rate)
        audio.volume = volume
        guard audio.play() else { throw CocoaError(.fileReadUnknown) }
        sound = audio
        clip = (chunk, result.words)
        timeline.beginClip(chunk, duration: audio.duration)
        publishProgress()
        nextWord = 0
        state = .speaking
        clock = Task { [weak self] in
            while !Task.isCancelled, let self {
                if state == .speaking {
                    while nextWord < result.words.count {
                        let word = result.words[nextWord]
                        guard (word.highlightStart ?? word.start) <= audio.currentTime else { break }
                        position(in: chunk, offset: word.location)
                        nextWord += 1
                    }
                    if !audio.isPlaying {
                        advance(past: chunk)
                        return
                    }
                    publishProgress(onTick: true)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func advance(past chunk: NSRange) {
        timeline.complete(chunk, rate: rate, now: ProcessInfo.processInfo.systemUptime)
        cursor = NSMaxRange(chunk)
        publishProgress()
        if state == .paused { cancelAudio() } else { playNext() }
    }

    private func position(in chunk: NSRange, offset: Int) {
        guard state == .speaking, offset >= 0, offset < chunk.length else { return }
        if usingSystemVoice { timeline.startSystem(at: ProcessInfo.processInfo.systemUptime) }
        setWord(reading.word(at: chunk.location + offset))
    }

    private func setWord(_ range: NSRange?) {
        if let range {
            timeline.markWord(range)
            publishProgress()
        }
        guard word != range else { return }
        word = range
        onPosition?()
    }

    private func publishProgress(onTick: Bool = false) {
        let snapshot = timeline.progress(audioTime: sound?.currentTime ?? 0, rate: rate,
                                         now: ProcessInfo.processInfo.systemUptime)
        // The highlight clock samples at 60 Hz. Invalidate the UI only when
        // a displayed second changes or a playback event updates the estimate.
        if !onTick || progress.elapsedSeconds.rounded() != snapshot.elapsedSeconds.rounded() {
            progress = snapshot
        }
    }

    private func cancelAudio() {
        synthesis?.cancel()
        synthesis = nil
        preload?.cancel()
        preload = nil
        clock?.cancel()
        clock = nil
        sound?.stop()
        sound = nil
        clip = nil
        system.stop()
        usingSystemVoice = false
    }
}
