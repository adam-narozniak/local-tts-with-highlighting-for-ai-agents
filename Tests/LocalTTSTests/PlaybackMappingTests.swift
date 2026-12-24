import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

private let expanded = "let route = \"🌲\"\nprint(route)"
private let compact = "print(route)"

private func reply(_ code: String, tail: String = "Café.", role: ChatRole = .assistant) throws -> ChatMessage {
    let text = "Start.\nprint(0)\nCross the bridge.\n\(code)\nPath\nNorth\n\(tail)"
    let source = text as NSString
    let table = try #require(TableLayout(headers: [source.range(of: "Path")], rows: [[source.range(of: "North")]]))
    return ChatMessage(id: "reply", role: role, text: text,
                       codeRanges: [source.range(of: "print(0)"), source.range(of: code)], tables: [table])
}

private func window(_ reply: ChatMessage, streaming: Bool = false) -> ChatWindowSnapshot {
    window([reply], streaming: streaming)
}

private func window(_ messages: [ChatMessage], streaming: Bool = false) -> ChatWindowSnapshot {
    let chat = ChatSnapshot(messages: messages, selection: nil, isStreaming: streaming)
    return ChatWindowSnapshot(panes: [.main: chat], focused: .main)
}

// A catalog with no runtime keeps tests off both speech engines, even
// if the scheduled preparation runs before the player is paused.
@MainActor func silentPlaybackModel() throws -> (AppModel, cleanup: () -> Void) {
    let suite = "LocalTTS.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let voice = Voice(id: "af_heart", name: "Test", language: "en")
    try JSONEncoder().encode([voice]).write(to: folder.appending(path: "voices.json"))
    let model = AppModel(defaults: defaults, volume: 0, directory: folder)
    return (model, {
        model.shutdown()
        defaults.removePersistentDomain(forName: suite)
    })
}

@MainActor private func withPlayback(streaming: Bool = false, check: (AppModel) throws -> Void) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.play(.latest, from: try window(reply(expanded), streaming: streaming))
    try check(model)
}

@Test @MainActor func playbackMappingFailureEndsStreaming() async throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.play(.latest, from: try window(reply(expanded), streaming: true))
    try #require(model.player.streaming)
    // Missing runtime intentionally exercises the actual synthesis failure.
    for _ in 0..<100 where model.player.active {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.player.problem != nil && model.notice == model.player.problem)
    #expect(!model.player.active && !model.player.streaming)
}

@Test @MainActor func playbackMappingDiscardsAnInFlightSeekOnlyOnReplacement() async throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let player = model.player
    model.play(.latest, from: try window(reply(expanded)))
    player.toggle()
    let updated = try reply(compact)
    let fresh = window(updated)
    let replacement = window([updated, ChatMessage(id: "other", role: .assistant, text: "A new answer.")])
    let offset = try #require(player.reading.words.last?.location)
    var positions: [Int] = []
    player.onPosition = { [weak player] in
        if let position = player?.word?.location { positions.append(position) }
    }
    await model.requestSeek {
        model.apply(fresh)
        return offset
    }.value
    #expect(positions.first == offset)

    // The pending menu command has already taken its request number.
    // Its result can replace playback during a click on the old reading.
    model.play(.latest, from: fresh)
    player.toggle()
    positions.removeAll()
    await model.requestSeek {
        model.play(.latest, from: replacement)
        player.toggle()
        return 2
    }.value
    #expect(player.state == .paused && player.word == nil)
    #expect(positions.isEmpty)
}

@Test @MainActor func playbackMappingRefreshesBothSidesOfAShrinkingCodeBlock() throws {
    try withPlayback { model in
        let player = model.player
        player.toggle()
        let spoken = "Start.\n\nCross the bridge.\n\nPath\nNorth\nCafé." as NSString
        let before = spoken.range(of: "Cross")
        player.seek(to: before.location)
        let progress = player.progress
        model.policy = .read
        model.tables.announceSize = true
        let updated = try reply(compact)
        model.apply(window(updated))

        #expect(player.state == .paused && player.progress == progress)
        #expect(player.word == before)
        #expect(player.reading.text == spoken as String)
        // Even before the changed block, layout validates the full message.
        let marker = try #require(model.marker()?.0)
        #expect(marker.message == updated)
        #expect(marker.word == (updated.text as NSString).range(of: "Cross"))
        for code in updated.codeRanges {
            #expect(player.reading.offset(in: updated.id, at: code.location) == nil)
        }
        let after = (updated.text as NSString).range(of: "North")
        let offset = try #require(player.reading.offset(in: updated.id, at: after.location))
        #expect(offset == spoken.range(of: "North").location)
        player.seek(to: offset)
        #expect(model.marker()?.0.word == after)
    }
}

@Test @MainActor func playbackMappingRejectsChangedProseAndSpeaker() throws {
    try withPlayback { model in
        model.player.toggle()
        model.player.seek(to: 0)
        let original = try #require(model.marker()?.0.message)
        for unsafe in try [reply(compact, tail: "Cafe\u{301}."), reply(compact, tail: "Café. More."),
                           reply(compact, role: .user)] {
            model.apply(window(unsafe))
            #expect(model.marker()?.0.message == original)
        }
    }
}

@Test @MainActor func playbackMappingExtendsStreamingProseAsSkippedCodeChanges() throws {
    try withPlayback(streaming: true) { model in
        let player = model.player
        let offset = (player.reading.text as NSString).range(of: "North").location
        player.seek(to: offset)
        let updated = try reply(compact, tail: "Café. Continue")
        model.apply(window(updated, streaming: true))
        #expect(player.playing && player.word?.location == offset)
        #expect(player.reading.text.hasSuffix("Café. Continue"))
        let marker = try #require(model.marker()?.0)
        #expect(marker.message == updated)
        #expect(marker.word == (updated.text as NSString).range(of: "North"))

        let finished = try reply(compact, tail: "Café. Continue uphill.")
        model.apply(window(finished))
        let last = try #require(player.reading.words.last)
        #expect(player.reading.source(for: last)?.range == (finished.text as NSString).range(of: "uphill."))
    }
}

@Test @MainActor func playbackMappingOnlyFinalizesTheMatchingStreamingTable() throws {
    let prompt = ChatMessage(id: "prompt", role: .user, text: "Which trail?")
    let table = try #require(TableLayout(headers: [NSRange(location: 0, length: 4)],
                                         rows: [[NSRange(location: 5, length: 5)]]))
    let partial = ChatMessage(id: "table", role: .assistant, text: "Path\nNorth", tables: [table])
    let replacement = ChatMessage(id: "other", role: .assistant, text: "Another answer.")
    let edited = ChatMessage(id: partial.id, role: .assistant, text: "Another answer.")
    let changedRole = ChatMessage(id: partial.id, role: .user, text: partial.text, tables: [table])
    try withPlayback { model in
        model.tables.announceSize = true
        let player = model.player
        for last in [[], [replacement], [changedRole], [partial, replacement], [edited]] {
            model.play(.latest, from: window([prompt, partial], streaming: true))
            try #require(player.state == .waiting && player.reading.text.isEmpty)
            model.apply(window([prompt] + last))
            #expect(player.state == .finished && player.reading.text.isEmpty)
        }
        model.play(.latest, from: window([prompt, partial], streaming: true))
        model.apply(window([prompt, partial]))
        #expect(player.state == .preparing && player.reading.text.contains("North"))
    }
}

private func trailingTable(_ code: String, cell: String = "North") throws -> ChatMessage {
    let text = "Start.\n\(code)\nLook here.\nPath\n\(cell)"
    let source = text as NSString
    let table = try #require(TableLayout(headers: [source.range(of: "Path")], rows: [[source.range(of: cell)]]))
    return ChatMessage(id: "reply", role: .assistant, text: text,
                       codeRanges: [source.range(of: code)], tables: [table])
}

@Test @MainActor func playbackMappingChecksUnspokenCellsWhenCodeShrinks() throws {
    try withPlayback { model in
        model.tables.announceSize = true
        let start = try trailingTable(expanded)
        for cell in ["South", "Northwest"] {
            model.play(.latest, from: window(start, streaming: true))
            model.player.toggle()
            try #require(model.player.reading.waitingForTable)
            model.apply(try window(trailingTable(compact, cell: cell)))
            let spoken = model.player.reading.text
            if cell == "South" {
                #expect(spoken == "Start.\n\nLook here.")
            } else {
                #expect(spoken.contains("Northwest"))
            }
            #expect(!model.player.streaming)
        }
    }
}

@Test @MainActor func playbackMappingWaitsForStreamingTableStructureToReturn() throws {
    try withPlayback { model in
        let player = model.player
        let start = try trailingTable(expanded)
        let shorter = try trailingTable(compact)
        let unstructured = ChatMessage(id: shorter.id, role: .assistant, text: shorter.text, codeRanges: shorter.codeRanges)
        let partial = try #require(TableLayout(headers: [(shorter.text as NSString).range(of: "Path")], rows: []))
        let lostRow = ChatMessage(id: shorter.id, role: .assistant, text: shorter.text,
                                  codeRanges: shorter.codeRanges, tables: [partial])
        model.tables.announceSize = true
        model.play(.latest, from: window(start, streaming: true))
        player.toggle()
        let original = player.reading.text
        for incomplete in [unstructured, lostRow] {
            model.apply(window(incomplete, streaming: true))
            #expect(player.streaming && player.reading.waitingForTable)
            #expect(player.reading.text == original)
        }
        model.apply(window(shorter, streaming: true))
        #expect(player.streaming && player.reading.waitingForTable)
        model.apply(window(shorter))
        #expect(!player.streaming && !player.reading.waitingForTable)
        #expect(player.reading.text.contains("1 row") && player.reading.text.contains("North"))
    }
}

@Test @MainActor func playbackMappingRetriesIncompleteFinalTablesForABoundedTime() throws {
    try withPlayback { model in
        let player = model.player
        let table = try #require(TableLayout(headers: [NSRange(location: 0, length: 4)],
                                             rows: [[NSRange(location: 5, length: 5)]]))
        let start = ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth", tables: [table])
        let flat = ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth\nContinue.")
        let final = ChatMessage(id: "reply", role: .assistant, text: flat.text, tables: [table])
        model.tables.announceSize = true
        for recover in [false, true] {
            model.play(.latest, from: window(start, streaming: true))
            model.apply(window(flat))
            #expect(player.streaming && player.state == .waiting && player.reading.text.isEmpty)
            if recover {
                model.apply(window(final))
                #expect(!player.streaming && player.state == .preparing)
                #expect(player.reading.text.contains("1 row") && player.reading.text.hasSuffix("Continue."))
            } else {
                for _ in 0..<4 { model.apply(window(flat)) }
                #expect(!player.streaming && player.state == .finished && player.reading.text.isEmpty)
            }
        }
    }
}

@Test @MainActor func playbackMappingRecoversWhenANarratedTableLosesItsRoles() throws {
    try withPlayback { model in
        let player = model.player
        let start = try reply(expanded, tail: "Continue")
        let flat = ChatMessage(id: start.id, role: .assistant, text: start.text, codeRanges: start.codeRanges)
        let final = try reply(compact, tail: "Continue past the sign.")
        model.tables.announceSize = true
        for streaming in [true, false] {
            model.play(.latest, from: window(start, streaming: true))
            player.toggle()
            let original = player.reading.text
            try #require(!player.reading.waitingForTable && original.contains("1 row"))
            model.apply(window(flat, streaming: streaming))
            #expect(player.streaming && player.reading.text == original)
            model.apply(window(final))
            #expect(!player.streaming && player.reading.text.hasSuffix("Continue past the sign."))
        }
    }
}

@Test @MainActor func playbackMappingNeverPromotesASkippedBlockToStreamingProse() throws {
    func message(_ code: String, marked: Bool, tail: String = "") -> ChatMessage {
        let text = "Start.\n\(code)\(tail)"
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: marked ? [(text as NSString).range(of: code)] : [])
    }
    try withPlayback { model in
        let player = model.player
        model.play(.latest, from: window(message(expanded, marked: true), streaming: true))
        player.toggle()
        model.apply(window(ChatMessage(id: "reply", role: .assistant, text: "Start."), streaming: true))
        for code in [compact, expanded] {
            model.apply(window(message(code, marked: false), streaming: true))
            #expect(player.streaming && player.reading.text == "Start.")
        }
        // The count alone is insufficient if only a newer block is marked.
        let flat = "Start.\n\(expanded)\nOther code"
        let shifted = ChatMessage(id: "reply", role: .assistant, text: flat,
                                  codeRanges: [(flat as NSString).range(of: "Other code")])
        model.apply(window(shifted, streaming: true))
        #expect(player.streaming && player.reading.text == "Start.")
        model.apply(window(message(compact, marked: true, tail: "\nContinue.")))
        #expect(!player.streaming && player.reading.text == "Start.\n\nContinue.")
    }
}

@Test @MainActor func playbackMappingWaitsForAMissingInteriorCodeRole() throws {
    try withPlayback { model in
        let player = model.player
        let start = try reply(expanded)
        let shorter = try reply(compact)
        let flat = ChatMessage(id: shorter.id, role: .assistant, text: shorter.text,
                               codeRanges: Array(shorter.codeRanges.prefix(1)), tables: shorter.tables)
        model.play(.latest, from: window(start, streaming: true))
        player.toggle()
        let spoken = player.reading.text
        model.apply(window(flat, streaming: true))
        #expect(player.streaming && player.reading.text == spoken)
        model.apply(try window(reply(compact, tail: "Café. Continue.")))
        #expect(!player.streaming && player.reading.text == spoken + " Continue.")
    }
}

@Test @MainActor func playbackMappingChecksCoverageOfEachShiftedCodeBlock() throws {
    func message(first: String, covered: String, tail: String = "") -> ChatMessage {
        let text = "Start.\n\(first)\nLook.\nB()\nC()\(tail)"
        let source = text as NSString
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: [source.range(of: first), source.range(of: covered)])
    }
    try withPlayback { model in
        let player = model.player
        let start = message(first: "A()", covered: "B()\nC()")
        model.play(.latest, from: window(start, streaming: true))
        player.toggle()
        let partial = message(first: "A", covered: "B()", tail: "\nContinue.")
        model.apply(window(partial, streaming: true))
        #expect(player.streaming && player.reading.text == "Start.\n\nLook.")
        let final = message(first: "A", covered: "B()\nC()", tail: "\nContinue.")
        model.apply(window(final))
        #expect(!player.streaming && player.reading.text == "Start.\n\nLook.\n\nContinue.")
    }
}

@Test @MainActor func playbackMappingAcceptsSplittingAndMergingFullyCoveredCode() throws {
    func message(split: Bool, first: String = "A()", tail: String = "") -> ChatMessage {
        let text = "Start.\n\(first)\nB()\(tail)"
        let blocks = split ? [first, "B()"] : ["\(first)\nB()"]
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: blocks.map { (text as NSString).range(of: $0) })
    }
    try withPlayback { model in
        for split in [true, false] {
            for first in ["A()", "A", "A longer call()"] {
                model.play(.latest, from: window(message(split: split, tail: "\nLook."), streaming: true))
                model.player.toggle()
                model.apply(window(message(split: !split, first: first, tail: "\nLook. Continue.")))
                #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nLook. Continue.")
            }
            model.play(.latest, from: window(message(split: split), streaming: true))
            model.player.toggle()
            let final = message(split: true, first: "A", tail: "\nContinue.")
            let partial = ChatMessage(id: final.id, role: .assistant, text: final.text,
                                      codeRanges: Array(final.codeRanges.prefix(1)))
            model.apply(window(partial, streaming: true))
            #expect(model.player.streaming && model.player.reading.text == "Start.")
            model.apply(window(final))
            #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue.")
            model.play(.latest, from: window(message(split: split), streaming: true))
            model.player.toggle()
            let reference = message(split: !split, first: "A", tail: "\nB() is a call.")
            model.apply(window(reference))
            #expect(model.player.reading.text == "Start.\n\nB() is a call.")
        }
    }
}

@Test @MainActor func playbackMappingWaitsForAnUnmarkedGrowingCodeLine() throws {
    func message(_ first: String, _ last: String, marked: Bool, tail: String = "") -> ChatMessage {
        let text = "Start.\n\(first)\n\(last)\(tail)"
        let blocks = marked ? [first, last] : [first]
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: blocks.map { (text as NSString).range(of: $0) })
    }
    try withPlayback { model in
        let player = model.player
        model.play(.latest, from: window(message("A()", "pri", marked: true), streaming: true))
        player.toggle()
        model.apply(window(message("A", "print(x)", marked: false, tail: "\nContinue."), streaming: true))
        #expect(player.streaming && player.reading.text == "Start.")
        model.apply(window(message("A", "print(x)", marked: true, tail: "\nContinue.")))
        #expect(!player.streaming && player.reading.text == "Start.\n\nContinue.")
    }
}

@Test @MainActor func playbackMappingAcceptsTrailingWhitespaceBetweenGrowingBlocks() throws {
    func message(_ first: String, _ rest: String) -> ChatMessage {
        let text = "Start.\n\(first)\n " + rest
        let blocks = rest.isEmpty ? [first] : [first, "B()"]
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: blocks.map { (text as NSString).range(of: $0) })
    }
    try withPlayback { model in
        let player = model.player
        for first in ["A()", "A"] {
            model.play(.latest, from: window(message("A()", ""), streaming: true))
            player.toggle()
            model.apply(window(message(first, "\nB()"), streaming: true))
            #expect(player.streaming && player.reading.text == "Start.")
            model.apply(window(message(first, "\nB()\nContinue.")))
            #expect(!player.streaming && player.reading.text == "Start.\n\nContinue.")
        }
    }
}

@Test @MainActor func playbackMappingRecoversAfterATruncatedCodeCapture() throws {
    func message(_ body: String, marking code: String) -> ChatMessage {
        let text = "Start.\n\(body)"
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: [(text as NSString).range(of: code)])
    }
    try withPlayback { model in
        let player = model.player
        let block = "A()\nB()\nC()"
        let start = message(block, marking: block)
        let final = message(block + "\nContinue.", marking: block)
        for first in ["A()", "A"] {
            model.play(.latest, from: window(start, streaming: true))
            player.toggle()
            // First the trailing lines vanish completely. Then one
            // returns as plain text before its code role is restored.
            model.apply(window(message(first, marking: first), streaming: true))
            #expect(player.streaming && player.reading.text == "Start.")
            model.apply(window(message(first + "\nB()", marking: first), streaming: true))
            #expect(player.streaming && player.reading.text == "Start.")
            model.apply(window(message(block + "\nContinue.", marking: first), streaming: true))
            #expect(player.streaming && player.reading.text == "Start.")
            model.apply(window(final))
            #expect(!player.streaming && player.reading.text == "Start.\n\nContinue.")
        }
    }
}

@Test @MainActor func playbackMappingPreservesCodeSeparatorsAndKnownProse() throws {
    func message(_ code: String, tail: String) -> ChatMessage {
        let text = "Start.\n\(code)\(tail)"
        return ChatMessage(id: "reply", role: .assistant, text: text,
                           codeRanges: [(text as NSString).range(of: code)])
    }
    try withPlayback { model in
        let player = model.player
        for (code, tail) in [("A()\n", ""), ("A()\nB()", "\nB() is a call.")] {
            model.play(.latest, from: window(message(code, tail: tail), streaming: true))
            player.toggle()
            let spoken = player.reading.text
            let addition = tail.isEmpty ? "\nContinue." : " Continue."
            model.apply(window(message("A()", tail: tail + addition)))
            #expect(!player.streaming && player.reading.text == spoken + (tail.isEmpty ? "\n\nContinue." : addition))
        }

        model.play(.latest, from: window(message("A()\nB()", tail: "\nB()"), streaming: true))
        player.toggle()
        let spoken = player.reading.text
        let missing = message("A()", tail: "\nB()\nB() is a call.")
        model.apply(window(missing, streaming: true))
        #expect(player.streaming && player.reading.text == spoken)
        let restored = message("A()\nB()", tail: "\nB() is a call.")
        model.apply(window(restored))
        #expect(!player.streaming && player.reading.text == spoken + " is a call.")
        #expect(player.reading.offset(in: restored.id, at: (restored.text as NSString).range(of: "B()").location) == nil)
    }
}

@Test @MainActor func playbackMappingEndsOnEditedProseBeforeSkippedCode() throws {
    try withPlayback { model in
        let player = model.player
        let edited = "Edited introduction.\n\(compact)"
        let next = ChatMessage(id: "reply", role: .assistant, text: edited,
                               codeRanges: [(edited as NSString).range(of: compact)])
        model.play(.latest, from: try window(reply(expanded), streaming: true))
        player.toggle()
        let spoken = player.reading.text
        model.apply(window(next, streaming: true))
        #expect(!player.streaming && player.reading.text == spoken)
    }
}

@Test @MainActor func playbackMappingKeepsAdjacentBlocksSeparate() throws {
    func capture(_ first: String, secondMarked: Bool, finished: Bool) throws -> ChatMessage {
        var content = [
            Node(id: "lead", role: "AXStaticText", text: "Start."),
            Node(id: "first", role: "AXGroup", classes: ["CodeBlock-a"],
                 children: [Node(id: "a", role: "AXStaticText", text: first)]),
            Node(id: "second", role: "AXGroup", classes: [secondMarked ? "CodeBlock-b" : "Paragraph-b"],
                 children: [Node(id: "b", role: "AXStaticText", text: "B()")])
        ]
        if finished { content.append(Node(id: "after", role: "AXStaticText", text: "Continue.")) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: content)
        return try #require(Transcript(turns: [turn], streaming: !finished).passages.first?.message)
    }
    try withPlayback { model in
        let start = try capture("A()", secondMarked: true, finished: false)
        #expect(start.codeRanges.count == 2)
        model.play(.latest, from: window(start, streaming: true))
        model.player.toggle()
        model.apply(try window(capture("A", secondMarked: false, finished: false), streaming: true))
        #expect(model.player.streaming && model.player.reading.text == "Start.")
        model.apply(try window(capture("A", secondMarked: true, finished: true)))
        #expect(model.player.reading.text == "Start.\n\nContinue.")
    }
}

@Test @MainActor func playbackMappingUsesUntrimmedTablePositions() throws {
    func message(_ final: Bool) throws -> ChatMessage {
        let header = "\u{a0}Path"
        let text = header + "\nNorth" + (final ? "\nSouth\nContinue." : "")
        let source = text as NSString
        let rows = (final ? ["North", "South"] : ["North"]).map { [source.range(of: $0)] }
        let table = try #require(TableLayout(headers: [source.range(of: header)], rows: rows))
        return ChatMessage(id: "reply", role: .assistant, text: text, tables: [table])
    }
    try withPlayback { model in
        model.tables.announceSize = true
        model.play(.latest, from: try window(message(false), streaming: true))
        try #require(model.player.reading.waitingForTable)
        model.apply(try window(message(true)))
        let text = model.player.reading.text
        #expect(text.contains("2 rows") && text.hasSuffix("Continue."))
    }
}

@Test @MainActor func playbackMappingRemapsProseWhileAnInterruptedTableStaysWithheld() throws {
    try withPlayback { model in
        let player = model.player
        let start = try trailingTable(expanded)
        let shorter = try trailingTable(compact)
        let prompt = ChatMessage(id: "next", role: .user, text: "Which trail?")
        model.tables.announceSize = true
        model.play(.latest, from: window(start, streaming: true))
        player.toggle()
        let word = try #require(player.reading.words.last)
        player.seek(to: word.location)
        for reply in [shorter, start] {
            model.apply(window([reply, prompt]))
            #expect(!player.streaming && player.reading.waitingForTable)
            #expect(player.state == .paused && player.word == word)
            let marker = try #require(model.marker()?.0)
            #expect(marker.message == reply)
            #expect(marker.word == (reply.text as NSString).range(of: "here."))
            #expect(player.reading.offset(in: reply.id, at: marker.word.location) == word.location)
        }
        let unstructured = ChatMessage(id: shorter.id, role: .assistant, text: shorter.text, codeRanges: shorter.codeRanges)
        for unsafe in try [trailingTable(compact, cell: "South"), unstructured] {
            model.apply(window([unsafe, prompt]))
            #expect(model.marker()?.0.message == start)
            #expect(player.reading.waitingForTable && player.reading.text == "Start.\n\nLook here.")
        }
    }
}
