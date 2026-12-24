import Foundation
import ReaderCore
import Testing
@testable import LocalTTS

@Test func progressLabelsMatchWebPlayer() {
    let labels = PlaybackProgress(elapsedSeconds: 65.6, totalSeconds: 3700.1, currentWords: 34, totalWords: 184)
    #expect(labels.elapsedText == "1:06")
    #expect(labels.totalText == "1:01:40")
    #expect(labels.timeText == "1:06 / 1:01:40")
    #expect(labels.wordText == "34 / 184 words")
}

@Test func measuredKokoroClipsReplaceEstimatesWithoutWallTimeGaps() {
    let input = "One, two. Three, four!"
    let reading = Reading([Passage(id: "m", text: input)], policy: .read)
    var timeline = PlaybackTimeline()
    timeline.update(words: reading.words)
    let first = reading.sentences[0]
    timeline.beginClip(first, duration: 2)
    timeline.markWord(reading.words[1])
    let progress = timeline.progress(audioTime: 1.3, rate: 1, now: 0)
    #expect(progress.currentWords == 2)
    #expect(progress.elapsedSeconds == 1.3)
    #expect(progress.totalSeconds == 2 + 120.0 / 175)
    let faster = timeline.progress(audioTime: 1.3, rate: 2, now: 50)
    #expect(faster.elapsedSeconds == 0.65)
    #expect(faster.totalSeconds == progress.totalSeconds / 2)
    timeline.complete(first, rate: 2, now: 60)
    #expect(timeline.progress(audioTime: 0, rate: 2, now: 85).elapsedSeconds == 1)
    timeline.beginClip(reading.sentences[1], duration: 1)
    timeline.complete(reading.sentences[1], rate: 1, now: 100)
    let finished = timeline.progress(audioTime: 0, rate: 1, now: 130)
    #expect(finished.timeText == "0:03 / 0:03")
    #expect(finished.wordText == "4 / 4 words")
}

@Test func systemTimeExcludesPauseAndSynthesis() {
    let reading = Reading([Passage(id: "m", text: "One two three.")], policy: .read)
    var timeline = PlaybackTimeline()
    timeline.update(words: reading.words)
    timeline.startSystem(at: 10)
    timeline.markWord(reading.words[0])
    timeline.startSystem(at: 10.1)
    timeline.pauseSystem(at: 10.5)
    let paused = timeline.progress(audioTime: 0, rate: 1.5, now: 99)
    #expect(paused.currentWords == 1)
    #expect(paused.elapsedSeconds == 0.5)
    timeline.startSystem(at: 100)
    timeline.complete(reading.sentences[0], rate: 1.5, now: 100.5)
    let done = timeline.progress(audioTime: 0, rate: 1.5, now: 150)
    #expect(done.elapsedSeconds == 1)
    #expect(done.totalSeconds == 1)
}

@Test @MainActor func waitingStreamingSeekingAndStopping() {
    let suite = "LocalTTS.progress.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let player = Player(defaults: defaults, volume: 0)
    let partial = "First 🎧 two three"
    player.load(Reading([Passage(id: "reply", text: partial)], policy: .read), streaming: true)
    player.toggle()
    #expect(player.state == .waiting)
    #expect(player.progress.wordText == "0 / 4 words")
    let more = Reading([Passage(id: "reply", text: partial + " and four")], policy: .read)
    player.extend(more, streaming: true)
    #expect(player.progress.totalWords == 6)
    #expect(player.progress.elapsedSeconds == 0)
    player.toggle()
    player.seek(to: more.words[4].location)
    #expect(player.progress.currentWords == 5)
    #expect(player.progress.elapsedSeconds == 4 * (60.0 / 175))
    player.seek(to: more.words[1].location)
    #expect(player.progress.currentWords == 2)
    #expect(player.progress.elapsedSeconds == 60.0 / 175)
    player.rate = 2
    #expect(player.progress.elapsedSeconds == 30.0 / 175)
    #expect(abs(player.progress.totalSeconds - 3 * (60.0 / 175)) < 0.0001)
    player.stop()
    #expect(player.progress.currentWords == 0)
    #expect(player.progress.elapsedSeconds == 0)
}
