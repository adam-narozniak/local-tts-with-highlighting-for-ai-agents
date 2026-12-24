import Foundation
import ReaderCore
import Testing
@testable import LocalTTS

@MainActor
private func player() -> Player {
    Player(defaults: UserDefaults(suiteName: "LocalTTS.tests")!, volume: 0)
}

@Test @MainActor func pausingIncompleteSentencesAndRejectingEdits() {
    let output = player()
    let opening = Reading([Passage(id: "m", text: "An incomplete sentence")], policy: .read)
    output.load(opening, streaming: true)
    output.toggle()
    #expect(output.state == .waiting)
    output.toggle()
    #expect(output.state == .paused)
    output.extend(Reading([Passage(id: "m", text: "Edited.")], policy: .read), streaming: false)
    #expect(output.reading.text == opening.text)
    output.seek(to: 4)
    #expect(output.word?.location == 3)
    output.stop()
    #expect(!output.active && output.word == nil)
}

@Test func kokoroSkipsOnlyExplicitlyUnpronounceablePassages() throws {
    func decode(_ json: String) throws -> Kokoro.Reply {
        try JSONDecoder().decode(Kokoro.Reply.self, from: Data(json.utf8))
    }
    let silent = try decode(#"{"id":7,"skipped":"noPhonemes"}"#)
    #expect(silent.id == 7)
    #expect(silent.clip == nil)
    #expect(throws: (any Error).self) { try decode(#"{"id":8,"error":"failed"}"#) }
    #expect(throws: (any Error).self) { try decode(#"{"id":9,"words":[]}"#) }
    #expect(throws: (any Error).self) { try decode(#"{"id":10,"skipped":"unknown"}"#) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KOKORO_BUNDLE"] != nil))
func renderSpeechThroughPrivatePipe() async throws {
    let bundle = try #require(ProcessInfo.processInfo.environment["KOKORO_BUNDLE"])
    let worker = Kokoro(directory: URL(fileURLWithPath: bundle))
    let result = try await worker.render("One 🎧 two.", voice: "af_heart")
    let again = try await worker.render("One 🎧 two.", voice: "af_heart")
    #expect(result.id == again.id)
    let clip = try #require(result.clip)
    #expect(clip.audio.starts(with: Data("RIFF".utf8)))
    #expect(clip.words.last?.location == 7)
    #expect((clip.words.last?.highlightStart ?? 0) > 0)

    // A preloaded sentence for the old setting must never supply audio or
    // seek times for the new one. Switching back can reuse the original.
    let short = try await worker.render("One 🎧 two.", voice: "af_heart", shortPauses: true)
    let trimmed = try #require(short.clip)
    #expect(short.id != result.id)
    #expect(trimmed.audio.count < clip.audio.count)
    #expect(trimmed.words.map(\.location) == clip.words.map(\.location))
    let restored = try await worker.render("One 🎧 two.", voice: "af_heart", shortPauses: false)
    #expect(restored.id == result.id)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KOKORO_BUNDLE"] != nil), arguments: [false, true])
@MainActor func kokoroContinuesAcrossStandaloneSeparators(shortPauses: Bool) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KOKORO_BUNDLE"])
    let suite = "LocalTTS.tests.separators.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Player(defaults: defaults, volume: 0, directory: URL(fileURLWithPath: path))
    defer { player.stop() }
    try #require(player.voice == "af_heart")
    player.shortPauses = shortPauses
    player.rate = 2
    // Link labels and the separator can arrive as separate paragraphs.
    let text = "Trail report\n · \nRoute-by-route distances\n•\n\u{fffc}\nMore directions follow.\n·"
    let reading = Reading([ReaderCore.Passage(id: "m", text: text)], policy: .skip)
    var positions = [NSRange]()
    player.onPosition = { [weak player] in
        if let word = player?.word { positions.append(word) }
    }
    player.load(reading)
    player.toggle()
    let deadline = ContinuousClock.now + .seconds(20)
    while player.active && .now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(player.problem == nil)
    #expect(player.state == .finished)
    let expected = ["Trail", "report", "Route-by-route", "distances", "More", "directions", "follow."]
    #expect(positions == expected.map { (text as NSString).range(of: $0) })
    #expect(player.progress.currentWords == player.progress.totalWords)
    #expect(player.progress.elapsedSeconds == player.progress.totalSeconds)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["KOKORO_BUNDLE"] != nil), arguments: [false, true])
@MainActor func playPauseSeekAndStopKokoro(shortPauses: Bool) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KOKORO_BUNDLE"])
    let suite = "LocalTTS.tests.kokoro.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Player(defaults: defaults, volume: 0, directory: URL(fileURLWithPath: path))
    #expect(player.voices.count == 28)
    player.voice = "af_heart"
    player.rate = 1
    player.shortPauses = shortPauses
    let text = "One, two, three, four, five. Now we are done!"
    player.load(Reading([ReaderCore.Passage(id: "m", text: text)], policy: .read))
    defer { player.stop() }
    player.toggle()
    let deadline = ContinuousClock.now + .seconds(15)
    while player.word == nil && player.active && .now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(player.state == .speaking)
    player.toggle()
    #expect(player.state == .paused)
    let paused = player.progress
    #expect(paused.totalWords == 9)
    #expect(paused.currentWords > 0)
    player.shortPauses.toggle()
    try await Task.sleep(for: .milliseconds(150))
    #expect(player.state == .paused)
    #expect(player.progress == paused)
    player.seek(to: 11)
    #expect(player.word?.location == 10)
    #expect(player.progress.currentWords == 3)
    #expect(player.progress.elapsedSeconds > 0)
    player.rate = 1.5
    #expect(player.progress.totalSeconds == paused.totalSeconds / 1.5)
    player.toggle()
    #expect(player.state == .speaking)
    player.jump(1)
    player.stop()
    try await Task.sleep(for: .milliseconds(600))
    #expect(!player.active && player.word == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_SPEECH_TEST"] == "1"
               && ProcessInfo.processInfo.environment["KOKORO_BUNDLE"] != nil),
      arguments: ["", "af_heart"])
@MainActor func maximumSpeedKeepsRealAudioAndHighlightClockTogether(voice: String) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KOKORO_BUNDLE"])
    let suite = "LocalTTS.tests.fast.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Player(defaults: defaults, volume: 0, directory: URL(fileURLWithPath: path))
    defer { player.stop() }
    player.voice = voice
    try #require(player.usesKokoro == !voice.isEmpty)
    let text = "One morning the warm sun rose above the hills and the birds began to sing along the quiet river as the fox followed the narrow path through the willow trees."
    let reading = Reading([ReaderCore.Passage(id: "m", text: text)], policy: .read)
    try #require(reading.sentences.count == 1)
    var positions = [NSRange]()
    player.onPosition = { [weak player] in
        if let word = player?.word { positions.append(word) }
    }
    player.load(reading)
    player.rate = 5
    player.toggle()
    // Exclude synthesis. Compare the measured clip duration with wall time
    // so an audio device silently clamping the rate cannot pass this test.
    let deadline = ContinuousClock.now + .seconds(15)
    while player.state == .preparing && .now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(player.state == .speaking)
    let start = ProcessInfo.processInfo.systemUptime
    let duration = player.progress.totalSeconds
    while player.active && .now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    #expect(player.state == .finished)
    #expect(player.problem == nil)
    #expect(positions == reading.words)
    #expect(duration > 1)
    #expect(abs(elapsed - duration) < 0.45)
    #expect(player.progress.elapsedSeconds == duration)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_SPEECH_TEST"] == "1"
               && ProcessInfo.processInfo.environment["KOKORO_BUNDLE"] != nil),
      arguments: ["", "af_heart"], [1.0, 5.0])
@MainActor func seekAcrossSentencesAndResume(voice: String, speed: Double) async throws {
    let path = try #require(ProcessInfo.processInfo.environment["KOKORO_BUNDLE"])
    let suite = "LocalTTS.tests.seek.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Player(defaults: defaults, volume: 0, directory: URL(fileURLWithPath: path))
    defer { player.stop() }
    if !voice.isEmpty { try #require(player.voices.contains { $0.id == voice }) }
    player.voice = voice
    let text = "An early trail winds into the forest. The next ridge follows the river. Home lies ahead."
    let reading = Reading([ReaderCore.Passage(id: "m", text: text)], policy: .read)
    var positions: [NSRange] = []
    player.onPosition = { [weak player] in
        if let word = player?.word { positions.append(word) }
    }
    func waitForPositions(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while positions.count < count && player.active && .now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(positions.count >= count)
    }

    player.load(reading)
    player.toggle()
    try await waitForPositions(1)
    player.toggle()
    try #require(player.state == .paused)
    if speed != player.rate { player.rate = speed }
    #expect(player.state == .paused)
    positions.removeAll()
    // A hit in the middle of "ridge" must restart at its beginning, even
    // when the new sentence needs a different clip or speech request.
    player.seek(to: reading.words[9].location + 2)
    #expect(player.state == .paused)
    #expect(player.word == reading.words[9])
    #expect(player.progress.currentWords == 10)
    player.toggle()
    try await waitForPositions(2)
    #expect(Array(positions.prefix(2)) == Array(reading.words[9...10]))

    // Within a playing Kokoro clip the player jumps directly on its
    // audio clock. The next timing event must still follow the target.
    positions.removeAll()
    player.seek(to: reading.words[9].location)
    #expect(player.playing)
    try await waitForPositions(2)
    #expect(Array(positions.prefix(2)) == Array(reading.words[9...10]))

    // The final click must win over callbacks from both earlier requests.
    player.seek(to: text.utf16.count - 1)
    positions.removeAll()
    player.seek(to: reading.words[1].location + 1)
    #expect(player.playing)
    #expect(player.progress.currentWords == 2)
    try await waitForPositions(2)
    #expect(Array(positions.prefix(2)) == Array(reading.words[1...2]))
}
