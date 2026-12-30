import AppKit
@testable import ChatGPTAccess
import Foundation
import ReaderCore
import Testing
@testable import LocalTTS

// Stationary checks leave the chat in place. Only liveHighlightContinuity
// scrolls, and only with separate opt-in and ChatGPT in the foreground.
private func liveReader() async throws -> ChatReader {
    if let id = ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_APP"] {
        let host = try #require(ChatApp(rawValue: id))
        let process = NSRunningApplication.runningApplications(withBundleIdentifier: host.rawValue).first
        return ChatReader(target: try #require(ChatTarget(process)))
    }
    return ChatReader(target: try #require(await ChatTarget.frontmost))
}

// Preparing detailed layout can rebuild the entire Rune tree. Keep the
// request active for the whole measurement and serialize changes to it.
@Suite(.serialized) @MainActor
struct StationaryLiveChecks {
    private func measure(_ check: (ChatReader) async throws -> Void) async throws {
        let chat = try await liveReader()
        let layout = TextLayoutAccess()
        layout.prepare(for: chat.target)
        defer { layout.stop() }
        try await Task.sleep(for: .seconds(2))
        try await check(chat)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_TEST"] == "1"))
    func liveChatPositions() async throws {
        try await measure(checkPositions)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_WORDS"] == "1"))
    func livePlainTextWordTargets() async throws {
        try await measure(checkPlainTextWordTargets)
    }
}

private func checkPositions(_ chat: ChatReader) async throws {
    let window = try await chat.snapshot(includeSelection: false)
    let readable = window.panes.filter { !$0.value.messages.isEmpty }
    let count = readable.count
    try #require(count > 0)
    for (pane, snapshot) in readable {
        try await checkPositions(chat, snapshot: snapshot, pane: pane)
    }
}

private func checkPositions(_ chat: ChatReader, snapshot: ChatSnapshot, pane: ChatPane) async throws {
    _ = try #require(await chat.viewport(in: pane))
    var count = 0
    for message in snapshot.messages.reversed() {
        let passage = Reading([Passage(id: message.id, text: message.text)], policy: .read)
        // Long replies may have no visible words near their beginning.
        // Locate a visible line, then verify the word and hit-test round trip.
        let range = NSRange(location: 0, length: message.text.utf16.count)
        let lines = await chat.bounds(for: message, range: range, in: pane)
        for line in lines {
            let point = CGPoint(x: line.midX, y: line.midY)
            guard let local = await chat.offset(at: point, in: message, pane: pane),
                  let offset = passage.offset(in: message.id, at: local),
                  let word = passage.word(at: offset) else { continue }
            guard let source = passage.source(for: word) else { continue }
            let sentence = passage.sentence(at: word.location).flatMap { passage.source(for: $0) }
            let spoken = SpokenRange(message: message, word: source.range, sentence: sentence?.range, follow: false)
            guard let sample = await chat.layout(for: snapshot.messages, spoken: spoken, scroll: .direct, in: pane),
                  let box = sample.word.first else { continue }
            #expect(sample.viewport.contains(box))
            if sentence != nil { #expect(sample.sentence.contains { $0.intersects(box) }) }
            if chat.target.app == .kiro {
                for line in sample.anchors.values {
                    let panel = MessageAnchors.buttonFrame(for: line, in: sample.viewport, allowNarrow: true)
                    #expect(panel?.intersects(box) != true)
                }
            } else {
                #expect(Set(sample.anchors.values.map(\.minX)).count <= 1)
            }
            let center = CGPoint(x: box.midX, y: box.midY)
            if let hit = await chat.word(at: center, in: snapshot.messages, pane: pane),
               hit.id == message.id, NSLocationInRange(hit.offset, source.range) {
                count += 1
                // With a real bottom boundary, check that an injected visual
                // displacement moves the highlight and its word hit together.
                let raised = box.offsetBy(dx: 0, dy: -24)
                if sample.pointsToBottom == 0, sample.viewport.contains(raised) {
                    let shifted = await chat.layout(for: snapshot.messages, spoken: spoken, scroll: .bounce(offsetY: -24), in: pane)
                    #expect(shifted?.word.first == raised)
                    let point = CGPoint(x: raised.midX, y: raised.midY)
                    let moved = await chat.word(at: point, in: snapshot.messages, pane: pane)
                    #expect(moved?.offset == hit.offset && moved?.id == hit.id)
                    #expect(moved?.frame == hit.frame?.offsetBy(dx: 0, dy: -24))
                    _ = await chat.layout(for: snapshot.messages, spoken: spoken, scroll: .direct, in: pane)
                }
            }
            if count == 10 { return }
        }
        if count > 0 { break }
    }
    #expect(count > 0)
}

// Use a stationary conversation. Link clicks intentionally belong to the
// host app. Start from the spoken text, so a failed hit test
// on a wrapped or styled word cannot silently remove it from the sample.
private func checkPlainTextWordTargets(_ chat: ChatReader) async throws {
    let window = try await chat.snapshot(includeSelection: false)
    let readable = window.panes.filter { !$0.value.messages.isEmpty }
    let count = readable.count
    try #require(count > 0)
    for (pane, snapshot) in readable {
        try await checkWords(chat, messages: snapshot.messages, pane: pane)
    }
}

private func checkWords(_ chat: ChatReader, messages: [ChatMessage], pane: ChatPane) async throws {
    let anchors = await chat.anchors(for: messages, in: pane)
    var count = 0, links = 0
    for message in messages where anchors[message.id] != nil {
        let linkRanges = await chat.linkRanges(for: message, in: pane)
        let passage = Passage(id: message.id, text: message.text, code: message.codeRanges, tables: message.tables)
        let reading = Reading([passage], policy: .skip)
        var visible = 0
        // A long side reply might have only its end in view.
        let words = reading.words
        let sample = words.prefix(190) + words.dropFirst(190).suffix(190)
        for word in sample {
            guard let source = reading.source(for: word),
                  let box = await chat.bounds(for: message, range: source.range, in: pane).first else { continue }
            let center = CGPoint(x: box.midX, y: box.midY)
            let hit = await chat.word(at: center, in: messages, pane: pane)
            if linkRanges.contains(where: { NSLocationInRange(source.range.location, $0) }) {
                #expect(hit == nil, "Host link at sample \(count)")
                links += 1
            } else {
                let matches = hit.map { $0.id == source.id && NSLocationInRange($0.offset, source.range) } ?? false
                #expect(matches, "Seek target at sample \(count)")
            }
            let sentence = reading.sentence(at: word.location).flatMap { reading.source(for: $0) }
            let spoken = SpokenRange(message: message, word: source.range, sentence: sentence?.range, follow: false)
            let layout = await chat.layout(for: messages, spoken: spoken, scroll: .direct, in: pane)
            #expect(layout?.sentence.contains { $0.intersects(box) } == true, "Sentence at sample \(count)")
            count += 1
            visible += 1
            if visible == 90 { break }
        }
    }
    #expect(count > 0)
    print("Checked \(count - links) seek targets, \(links) link words and \(count) sentence highlights.")
}

// The latest reply has no following prompt. Exercise that boundary separately
// in either pane. Keep conversation data out of assertion diagnostics.
private enum ContinuityCheck: String {
    case latest = "1", earlierMain = "earlier-main", earlierSide = "earlier-side"
}
private let continuityCheck = ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_CONTINUITY"]
    .flatMap(ContinuityCheck.init(rawValue:))

@Test(.enabled(if: continuityCheck != nil))
@MainActor func liveHighlightContinuity() async throws {
    guard let target = ChatTarget.frontmost, target.app == .chatGPT else {
        Issue.record("Bring ChatGPT to the foreground.")
        return
    }
    let reader = ChatReader(target: target)
    let window = try await reader.snapshot(includeSelection: false)
    let mode = try #require(continuityCheck)
    let panes = window.panes.keys.filter { ($0 != .main) == (mode == .earlierSide) }
    guard panes.count == 1, let pane = panes.first, var chat = window.panes[pane], !chat.isStreaming else {
        Issue.record("Open one completed conversation in the requested pane.")
        return
    }
    let replies = chat.messages.filter { $0.role == .assistant }
    let earlier = mode != .latest
    guard let reply = replies.dropLast(earlier ? 1 : 0).last,
          earlier || (reply.id == chat.messages.last?.id && !reply.codeRanges.isEmpty) else {
        Issue.record("Choose a long penultimate reply for earlier mode or a latest reply with code.")
        return
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let player = model.player
    model.play(.message(pane, reply), from: window)
    player.toggle() // Pause on the main actor before synthesis can start.
    let reading = player.reading
    let count = reading.words.count, refreshInterval = 35
    try #require(count > refreshInterval, "Choose a long reply that spans multiple screens.")
    var refreshes = 0, retries = 0, targets = 0, linkWords = 0
    // Classify links once in the accepted coordinates. A missing link
    // on a later scan must not turn a reserved click into a passing seek.
    let links = await reader.linkRanges(for: reply, in: pane)
    for (index, word) in reading.words.enumerated() {
        guard let original = reading.source(for: word) else {
            Issue.record("Missing original source at word \(index).")
            return
        }
        player.seek(to: word.location)
        var paired = false
        for attempt in 0...2 {
            if attempt > 0 {
                retries += 1
                try await Task.sleep(for: .milliseconds(150))
            }
            if attempt > 0 || index.isMultiple(of: refreshInterval) {
                guard ChatTarget.frontmost == target else {
                    Issue.record("ChatGPT lost focus during the scan.")
                    return
                }
                let refreshed = try await reader.snapshot(includeSelection: false)
                guard let updated = refreshed.panes[pane], !updated.isStreaming,
                      updated.messages.contains(where: { $0.id == reply.id && $0.role == reply.role }),
                      earlier || updated.messages.last?.id == reply.id else {
                    Issue.record("The selected conversation changed during the scan.")
                    return
                }
                chat = updated
                model.apply(refreshed)
                refreshes += 1
            }
            guard ChatTarget.frontmost == target else {
                Issue.record("ChatGPT lost focus at word \(index).")
                return
            }
            guard player.state == .paused, player.word == word,
                  player.reading.text.utf16.elementsEqual(reading.text.utf16),
                  let marker = model.marker()?.0, marker.message.id == reply.id, marker.message.role == reply.role,
                  (marker.message.text as NSString).substring(with: marker.word).utf16.elementsEqual(
                    (reply.text as NSString).substring(with: original.range).utf16),
                  player.reading.offset(in: reply.id, at: marker.word.location) == word.location else {
                Issue.record("Lost the active reply or its source mapping at word \(index).")
                return
            }
            let spoken = SpokenRange(message: marker.message, word: marker.word, sentence: marker.sentence, follow: true)
            guard let layout = await reader.layout(for: chat.messages, spoken: spoken, in: pane),
                  let box = layout.word.first, layout.sentence.contains(where: { $0.intersects(box) }) else { continue }
            if index == 0 {
                // The scan must bring an initially offscreen word into view.
                let lastRange = player.reading.source(for: reading.words[count - 1])?.range
                let end = try #require(lastRange)
                let visible = await reader.bounds(for: marker.message, range: end, in: pane)
                try #require(visible.isEmpty, "Choose a reply that spans multiple screens.")
            }
            let point = CGPoint(x: box.midX, y: box.midY)
            let hit = await reader.word(at: point, in: [marker.message], pane: pane)
            if links.contains(where: { NSLocationInRange(original.range.location, $0) }) {
                let reserved = hit == nil
                try #require(reserved, "Link claimed by the reader at word \(index).")
                linkWords += 1
            } else {
                let matches = hit.map { $0.id == reply.id && NSLocationInRange($0.offset, marker.word) } ?? false
                try #require(matches, "Seek target at word \(index).")
                targets += 1
            }
            paired = true
            break
        }
        try #require(paired, "Missing word or sentence highlight at word \(index).")
    }
    #expect(targets > 0)
    print("Checked \(count) highlights, \(targets) seek targets and \(linkWords) link words across \(refreshes) refreshes and \(retries) retries.")
}

// Open a long reply at its end. Check the last glyph independently of
// the buttons so this test cannot pass just because a message is missing.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_CLIPPED"] == "1"))
func liveAntigravityClippedReplies() async throws {
    let reader = try await liveReader()
    try #require(reader.target.app == .antigravity || reader.target.app.isHermes)
    let window = try await reader.snapshot(includeSelection: false)
    try #require(!window.panes.isEmpty)
    for (pane, snapshot) in window.panes {
        let reply = try #require(snapshot.messages.last)
        try #require(reply.role == .assistant)
        let text = reply.text as NSString
        let first = text.rangeOfComposedCharacterSequence(at: 0)
        let last = text.rangeOfComposedCharacterSequence(at: text.length - 1)
        let opening = await reader.bounds(for: reply, range: first, in: pane)
        let ending = await reader.bounds(for: reply, range: last, in: pane)
        try #require(opening.isEmpty && !ending.isEmpty)
        for phase in [ScrollPhase.idle, .direct, .wheel(timestamp: 1, interval: 1.0 / 60)] {
            let sample = await reader.layout(for: snapshot.messages, spoken: nil, scroll: phase, in: pane)
            let layout = try #require(sample)
            #expect(layout.anchors[reply.id] == nil)
        }
    }
}

// Explicit split-view check. Keep both conversations stationary with a
// visible Play target each. No events are posted to either pane.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_LIVE_SIDE_CHAT"] == "1"))
@MainActor func liveSideChat() async throws {
    let reader = try await liveReader()
    let window = try await reader.snapshot(includeSelection: false)
    let keys = window.panes.keys
    try #require(keys.contains(.main) && keys.count >= 2)
    let refreshed = try await reader.snapshot(includeSelection: false)
    #expect(Set(keys) == Set(refreshed.panes.keys))
    var viewports = [CGRect]()
    for (pane, snapshot) in window.panes {
        let messages = snapshot.messages
        let sample = await reader.layout(for: messages, spoken: nil, in: pane)
        let layout = try #require(sample)
        let viewport = layout.viewport
        #expect(viewports.allSatisfy { !$0.intersects(viewport) })
        viewports.append(viewport)
        let buttons = layout.anchors.values.compactMap {
            MessageButton.frame(for: $0, in: viewport, allowNarrow: reader.target.app.allowsNarrowButtons)
        }
        try #require(!buttons.isEmpty)
        #expect(buttons.allSatisfy { viewport.contains($0) })
        #expect(Set(buttons.map(\.minX)).count == 1)
        for other in window.panes.keys where other != pane {
            let otherArea = try #require(await reader.viewport(in: other))
            let point = CGPoint(x: otherArea.midX, y: otherArea.midY)
            let outside = await reader.word(at: point, in: messages, pane: pane)
            #expect(outside == nil)
        }
        print("Checked \(buttons.count) Play buttons in the \(pane == .main ? "main" : "side") chat.")
    }
}
