import Foundation
import ReaderCore
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

// The first capture and each restoration have complete roles. Each code
// line and table cell is unique within a message, even when prose repeats.
private func answer(_ lines: [String], split: Bool, marked: Int? = nil,
                    intro: String = "Start.", after: String = "", cell: String? = nil) throws -> ChatMessage {
    let text = ([intro] + lines + (after.isEmpty ? [] : [after])).joined(separator: "\n")
    let source = text as NSString
    let covered = lines.prefix(marked ?? lines.count)
    let blocks = split || covered.isEmpty ? Array(covered) : [covered.joined(separator: "\n")]
    var tables: [TableLayout] = []
    if let cell {
        tables = [try #require(TableLayout(headers: [source.range(of: "Path")], rows: [[source.range(of: cell)]]))]
    }
    return ChatMessage(id: "reply", role: .assistant, text: text,
                       codeRanges: blocks.map { source.range(of: $0) }, tables: tables)
}

private let target = ChatPane.side("reading")

// Another turn repeats the whole answer. The other pane reuses its ID
// and even offers a plausible continuation while it has keyboard focus.
private func window(_ reply: ChatMessage, streaming: Bool, focused: ChatPane = .main) -> ChatWindowSnapshot {
    let previous = ChatMessage(id: "earlier", role: .assistant, text: reply.text,
                               codeRanges: reply.codeRanges, tables: reply.tables)
    let other = ChatMessage(id: reply.id, role: .assistant, text: reply.text + " Other pane.",
                            codeRanges: reply.codeRanges, tables: reply.tables)
    return ChatWindowSnapshot(panes: [
        .main: ChatSnapshot(messages: [other], selection: nil, isStreaming: true),
        target: ChatSnapshot(messages: [previous, reply], selection: nil, isStreaming: streaming)
    ], focused: focused)
}

@Test(arguments: [false, true], [false, true])
@MainActor func readingContinuityModelPartialCode(split: Bool, stillGenerating: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let player = model.player
    let lines = ["A()", "B()", "C()"]
    let initial = try answer(lines, split: split)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    player.toggle()
    player.seek(to: 0)
    let progress = player.progress
    // The scan exposes B() without a role, omits C(), then adds prose.
    // The fully marked block returns within the two final retries.
    for tail in ["", "Continue."] {
        let partial = try answer(Array(lines.prefix(2)), split: true, marked: 1, after: tail)
        model.apply(window(partial, streaming: stillGenerating))
        #expect(player.reading.text == "Start.")
        #expect(player.streaming)
        #expect(player.progress == progress)
    }
    let restored = try answer(lines, split: !split, after: "Continue.")
    model.apply(window(restored, streaming: false))
    try #require(player.reading.text == "Start.\n\nContinue.")
    #expect(!player.streaming)
    let location = (restored.text as NSString).range(of: "Continue.")
    let offset = try #require(player.reading.offset(in: restored.id, at: location.location))
    player.seek(to: offset)
    #expect(model.marker()?.0.word == location)
}

private let titled = ["Plain text", "A(🌲)", "B()"]
private let compact = Array(titled.dropFirst())
private let opening = "Start. Echo first."
private let body = "Echo second.\nPath\nNorth\nEcho third."
private let spoken = opening + "\n\nEcho second.\n\nTable with 1 column and 1 row.\nColumns: Path.\nNorth.\n\nEcho third."

private enum Loss: CaseIterable {
    case lastCodeRole, allCodeRoles, tableRoles, everythingAfterCode

    func capture(_ lines: [String], split: Bool) throws -> ChatMessage {
        switch self {
        case .lastCodeRole, .allCodeRoles:
            let count = self == .lastCodeRole ? lines.count - 1 : 0
            return try answer(lines, split: split, marked: count, intro: opening, after: body, cell: "North")
        case .tableRoles:
            return try answer(lines, split: split, intro: opening, after: body)
        case .everythingAfterCode:
            return try answer(lines, split: split, intro: opening)
        }
    }
}

// Use the sentence to identify an occurrence independently of Reading's
// mapping. A symmetric error in both directions must still fail this check.
@MainActor private func checkEcho(_ sentence: String, in reply: ChatMessage, speech: String, model: AppModel) throws {
    let source = (reply.text as NSString).range(of: sentence)
    let spokenStart = (speech as NSString).range(of: sentence).location
    let player = model.player
    let offset = try #require(player.reading.offset(in: reply.id, at: source.location + 1))
    #expect(offset == spokenStart + 1)
    #expect(player.reading.offset(in: "earlier", at: source.location + 1) == nil)
    player.seek(to: offset)
    #expect(player.word == NSRange(location: spokenStart, length: 4))
    let marker = try #require(model.marker()?.0)
    #expect(marker.message == reply)
    #expect(marker.word == NSRange(location: source.location, length: 4))
    #expect(marker.sentence == source)
}

// Exhaust every ordered pair, including repeated losses. The active word
// precedes the damaged region and remains observable throughout the scan.
@Test(arguments: Loss.allCases, Loss.allCases)
@MainActor private func readingContinuityModelRefreshes(_ first: Loss, _ second: Loss) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let player = model.player
    let initial = try answer(titled, split: false, intro: opening, after: body, cell: "North")
    model.play(.message(target, initial), from: window(initial, streaming: true))
    player.toggle()
    try #require(player.reading.text == spoken)
    try checkEcho("Echo first.", in: initial, speech: spoken, model: model)
    let progress = player.progress
    let word = try #require(player.word)
    for snapshot in try [window(first.capture(compact, split: true), streaming: true, focused: target),
                         window(second.capture(titled, split: false), streaming: true)] {
        model.apply(snapshot)
        #expect(player.reading.text == spoken)
        #expect(player.streaming)
        #expect(player.state == .paused && player.word == word && player.progress == progress)
        let marker = try #require(model.marker()?.0)
        #expect(marker.message.id == initial.id && marker.word == word)
    }

    // Confirm one extension, then repeat it after completion with both
    // toolbar representations. Seeking into any skipped line must fail.
    let finalText = spoken + " Echo last."
    for (lines, split, streaming) in [(compact, true, true), (titled, false, false), (compact, false, false)] {
        let reply = try answer(lines, split: split, intro: opening, after: body + " Echo last.", cell: "North")
        let position = player.word
        model.apply(window(reply, streaming: streaming, focused: split ? target : .main))
        try #require(player.reading.text == finalText)
        #expect(player.streaming == streaming)
        #expect(player.state == .paused && player.word == position)
        for sentence in ["Echo first.", "Echo second.", "Echo third.", "Echo last."] {
            try checkEcho(sentence, in: reply, speech: finalText, model: model)
        }
        for line in lines {
            let start = (reply.text as NSString).range(of: line).location
            #expect(player.reading.offset(in: reply.id, at: start) == nil)
        }
    }

    let edited = try answer(titled, split: true, intro: "Revised.", after: body + " More.", cell: "North")
    model.apply(window(edited, streaming: true))
    #expect(!player.streaming && player.reading.text == finalText)
    #expect(player.word?.location == (finalText as NSString).range(of: "Echo last.").location)
}

@Test(arguments: Loss.allCases)
@MainActor private func readingContinuityModelEditedTable(after loss: Loss) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let initial = try answer(titled, split: false, intro: opening, after: body, cell: "North")
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    try checkEcho("Echo second.", in: initial, speech: spoken, model: model)
    let position = model.player.word
    model.apply(try window(loss.capture(compact, split: true), streaming: true))
    #expect(model.player.streaming && model.player.word == position)

    // The active word may have vanished. Reacquire its shifted position
    // on the next intact scan without another seek.
    let restored = try answer(compact, split: true, intro: opening, after: body, cell: "North")
    model.apply(window(restored, streaming: true, focused: target))
    let marker = try #require(model.marker()?.0)
    let sentence = (restored.text as NSString).range(of: "Echo second.")
    #expect(marker.message == restored && marker.sentence == sentence)
    #expect(marker.word == NSRange(location: sentence.location, length: 4))
    #expect(model.player.reading.offset(in: restored.id, at: sentence.location) == position?.location)

    // A changed, already narrated cell in a fully structured capture is
    // an edit. A later matching prefix must not reopen that old stream.
    let changed = body.replacingOccurrences(of: "North", with: "South")
    let edit = try answer(compact, split: false, intro: opening, after: changed + " More.", cell: "South")
    let old = try answer(titled, split: true, intro: opening, after: body + " More.", cell: "North")
    for reply in [edit, old] {
        model.apply(window(reply, streaming: true))
        #expect(!model.player.streaming && model.player.reading.text == spoken)
        #expect(model.player.word == position)
    }
}

// The tree can recycle an entire code block in place. A later unmarked
// revision of its *new* leaf is still skipped even if the spelling changed.
@Test @MainActor func readingContinuityModelReplacedCodeNodes() throws {
    func capture(_ id: String, _ text: String, marked: Bool, after: Bool) throws -> ChatMessage {
        var fields = [
            Node(id: "intro", role: "AXStaticText", text: "Start."),
            Node(id: "one", role: "AXGroup", classes: ["CodeBlock-1"],
                 children: [Node(id: "stable", role: "AXStaticText", text: "A()")]),
            Node(id: "two", role: "AXGroup", classes: [marked ? "CodeBlock-2" : "Paragraph-2"],
                 children: [Node(id: id, role: "AXStaticText", text: text)])
        ]
        if after { fields.append(Node(id: "after", role: "AXStaticText", text: "Continue.")) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture("initial", "B()", marked: true, after: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    for id in ["replacement", "another"] {
        model.apply(try window(capture(id, "B()", marked: true, after: false), streaming: true))
    }
    let ambiguous = try capture("replacement", "C()", marked: false, after: true)
    model.apply(window(ambiguous, streaming: false))
    #expect(model.player.streaming && model.player.reading.text == "Start.")
    model.apply(try window(capture("replacement", "C()", marked: true, after: true), streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue.")
}

@Test(arguments: [false, true], ["after", "replacement"])
@MainActor private func readingContinuityModelRecoversProseInsideATemporaryWrapper(attached: Bool, identity: String) throws {
    func capture(wrapped: Bool, addition: String, sample: [String] = ["A()"], base: String = "Continue.",
                 initial: Bool = false) throws -> ChatMessage {
        let intro = Node(id: "intro", role: "AXStaticText", text: "Start.")
        let code = sample.enumerated().map { index, text in
            Node(id: index == 0 ? "sample" : "rest-\(index)", role: "AXStaticText", text: text)
        }
        let after = Node(id: initial ? "after" : identity, role: "AXStaticText", text: base + (attached ? addition : ""))
        var content = [intro, Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"],
                                    children: wrapped ? code + [after] : code)]
        if !wrapped { content.append(after) }
        if !attached && !addition.isEmpty {
            content.append(Node(id: "more", role: "AXStaticText", text: String(addition.dropFirst())))
        }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: content)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    for tail in [" More.", " Continue."] {
        let (model, cleanup) = try silentPlaybackModel()
        defer { cleanup() }
        let initial = try capture(wrapped: false, addition: "", initial: true)
        let final = try capture(wrapped: false, addition: tail)
        model.play(.message(target, initial), from: window(initial, streaming: true))
        model.player.toggle()
        let speech = model.player.reading.text
        let shortened = try capture(wrapped: true, addition: "", sample: ["A"], base: "Cont")
        model.apply(window(shortened, streaming: true))
        #expect(model.player.streaming && model.player.reading.text == speech)
        for sample in [["A"], ["A()"], ["A", "()"], ["A", "(x)", ".run()"]] {
            let partial = try capture(wrapped: true, addition: attached ? tail : "", sample: sample)
            model.apply(window(partial, streaming: true))
            #expect(model.player.streaming && model.player.reading.text == speech)
        }
        model.apply(window(final, streaming: false))
        let suffix = attached ? tail : "\n" + tail.dropFirst()
        #expect(!model.player.streaming && model.player.reading.text == speech + suffix)
    }
}

@Test(arguments: [true, false], [true, false])
@MainActor private func readingContinuityModelRestoresInlineProse(firstKeepsID: Bool, splitDuringLoss: Bool) throws {
    func capture(wrapped: Bool, split: Bool, more: Bool = false) throws -> ChatMessage {
        let tail = more ? " More." : ""
        let intro = Node(id: "intro", role: "AXStaticText", text: "Start.")
        let sample = Node(id: "sample", role: "AXStaticText", text: "A()")
        let prose = split ? [
            Node(id: firstKeepsID ? "after" : "new", role: "AXStaticText", text: "Continue "),
            Node(id: firstKeepsID ? "new" : "after", role: "AXStaticText", text: "here." + tail)
        ] : [Node(id: "after", role: "AXStaticText", text: "Continue here." + tail)]
        let code = Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"], children: wrapped ? [sample] + prose : [sample])
        let body = Node(id: "body", role: "AXGroup", classes: ["Paragraph-1"], children: prose)
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: wrapped ? [intro, code] : [intro, code, body])
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let start = try capture(wrapped: false, split: false)
    model.play(.message(target, start), from: window(start, streaming: true))
    model.player.toggle()
    model.apply(try window(capture(wrapped: true, split: splitDuringLoss), streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "Start.\n\nContinue here.")
    let final = try capture(wrapped: false, split: true, more: true)
    model.apply(window(final, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue here. More.")
}

@Test(arguments: ["", "\n"], ["A()", "A", "A(longer)"])
@MainActor private func readingContinuityModelRecoversWhenCodeAndProseShareOneLeaf(separator: String, sample: String) throws {
    func capture(code: String, prose: String?) throws -> ChatMessage {
        let intro = Node(id: "intro", role: "AXStaticText", text: "Start.")
        let sample = Node(id: "sample", role: "AXStaticText", text: code)
        let box = Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"], children: [sample])
        var fields = [intro, box]
        if let prose { fields.append(Node(id: "after", role: "AXStaticText", text: prose)) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let start = try capture(code: "A()", prose: "Continue.")
    model.play(.message(target, start), from: window(start, streaming: true))
    model.player.toggle()
    let held = try capture(code: sample + separator + "Continue. More.", prose: nil)
    model.apply(window(held, streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "Start.\n\nContinue.")
    let full = try capture(code: "A()", prose: "Continue. More.")
    model.apply(window(full, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue. More.")
}

@Test(arguments: [true, false])
@MainActor private func readingContinuityModelRemembersProseSlotsAcrossReplacements(relocated: Bool) throws {
    func capture(_ id: String, wrapped: Bool = false, extra: String = "") throws -> ChatMessage {
        let intro = Node(id: "intro", role: "AXStaticText", text: "Start.")
        let sample = Node(id: "sample", role: "AXStaticText", text: "A()")
        let prose = Node(id: id, role: "AXStaticText", text: "Continue." + extra)
        let code = Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"], children: wrapped ? [sample, prose] : [sample])
        var fields = [intro, code]
        if !wrapped { fields.append(prose) }
        if relocated && !extra.isEmpty { fields.insert(Node(id: "replacement", role: "AXStaticText", text: "Continue."), at: 2) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let start = try capture("quote")
    model.play(.message(target, start), from: window(start, streaming: true))
    model.player.toggle()
    model.apply(try window(capture("quote", wrapped: true), streaming: true))
    model.apply(try window(capture("replacement"), streaming: true))
    let final = try capture("quote", extra: " More.")
    for _ in 0..<3 { model.apply(window(final, streaming: false)) }
    #expect(!model.player.streaming)
    #expect(model.player.reading.text == "Start.\n\nContinue." + (relocated ? "" : " More."))
}

@Test(arguments: 1..<13)
@MainActor private func readingContinuityModelSplitCode(at index: Int) throws {
    let code = "print(secret)"
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try answer([code], split: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    for separator in ["", "\n"] {
        let partial = "Start.\n" + code.prefix(index) + separator + code.dropFirst(index) + "\nContinue."
        let changed = ChatMessage(id: initial.id, role: initial.role, text: String(partial),
                                  codeRanges: [NSRange(location: 7, length: index)])
        model.apply(window(changed, streaming: false))
        #expect(model.player.streaming && model.player.reading.text == "Start.")
    }
    let restored = try answer([code], split: false, after: "Continue.")
    model.apply(window(restored, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue.")
}

@Test(arguments: [false, true])
@MainActor private func readingContinuityModelWithholdsAQuoteExposedFromCode(streaming: Bool) throws {
    func capture(intact: Bool) throws -> ChatGPTAccess.Passage {
        let body = Node(id: "sample", role: "AXStaticText", text: intact ? "A()\nB()" : "A()")
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [
            Node(id: "intro", role: "AXStaticText", text: "Start."),
            Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"], children: [body]),
            Node(id: intact ? "quote" : "unmarked", role: "AXStaticText", text: "B()")
        ])
        return try #require(Transcript(turns: [turn], streaming: false, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let original = try capture(intact: true)
    let partial = try capture(intact: false)
    model.play(.message(target, original.message), from: window(original.message, streaming: streaming))
    model.player.toggle()
    model.player.seek(to: 8)
    for _ in 0..<3 {
        model.apply(window(partial.message, streaming: false))
        let marker = try #require(model.marker()?.0)
        let mapped = try #require(partial.geometry(for: marker.message))
        #expect(mapped.runs.allSatisfy { $0.localRange(for: marker.word) == nil })
        #expect(model.player.reading.offset(in: "reply", at: partial.message.text.utf16.count - 3) == nil)
    }
    model.apply(window(original.message, streaming: false))
    let marker = try #require(model.marker()?.0)
    let restored = try #require(original.geometry(for: marker.message))
    #expect(restored.runs.filter { $0.localRange(for: marker.word) != nil }.map(\.sourceID) == ["quote"])
}

@Test @MainActor private func readingContinuityModelHandlesNestedTableRanges() throws {
    func table(_ id: String, _ node: Node) -> Node {
        let cell = Node(id: id + "-cell", role: "AXCell", children: [node])
        return Node(id: id, role: "AXTable", children: [Node(id: id + "-row", role: "AXRow", children: [cell])])
    }
    let inner = table("inner", Node(id: "value", role: "AXStaticText", text: "North"))
    let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [
        Node(id: "intro", role: "AXStaticText", text: "Start."), table("outer", inner),
        Node(id: "end", role: "AXStaticText", text: "Continue.")
    ])
    let original = try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    try #require(original.tables.count == 2 && original.tables.first?.range == original.tables.last?.range)
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    model.play(.message(target, original), from: window(original, streaming: true))
    model.player.toggle()
    let speech = model.player.reading.text
    let cut = ChatMessage(id: original.id, role: .assistant, text: "Start.\nContinue.")
    model.apply(window(cut, streaming: true))
    #expect(model.player.streaming && model.player.reading.text == speech)
    var appended = turn.content
    appended[2].text += " More."
    let updated = Transcript.Blocks(id: "reply", role: .assistant, content: appended)
    let final = try #require(Transcript(turns: [updated], streaming: false, pane: target).passages.first?.message)
    model.apply(window(final, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == speech + " More.")
}

@Test @MainActor private func readingContinuityModelWaitsForHeaderRoles() throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let header = NSRange(location: 0, length: 4), cell = NSRange(location: 5, length: 5)
    let good = try #require(TableLayout(headers: [header], rows: [[cell]]))
    let bad = try #require(TableLayout(headers: [], rows: [[header], [cell]]))
    func message(_ layout: TableLayout) -> ChatMessage {
        ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth", tables: [layout])
    }
    let initial = message(good)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.apply(window(message(bad), streaming: false))
    #expect(model.player.streaming && model.player.reading.text.isEmpty)
    model.apply(window(initial, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Table with 1 column and 1 row.\nColumns: Path.\nNorth.")
}

@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelRecoversAnInitiallyMissingHeader(spoken: Bool, grow: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let path = NSRange(location: 0, length: 4), north = NSRange(location: 5, length: 5)
    let south = NSRange(location: 11, length: 5)
    let provisional = try #require(TableLayout(headers: [], rows: [[path], [north]]))
    let extra = grow && !spoken
    let recovered = try #require(TableLayout(headers: [path], rows: extra ? [[north], [south]] : [[north]]))
    let start = ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth" + (spoken ? "\nBefore." : ""), tables: [provisional])
    model.play(.message(target, start), from: window(start, streaming: true))
    if model.player.playing { model.player.toggle() }
    let initial = model.player.reading.text
    let final = ChatMessage(id: start.id, role: .assistant, text: start.text + (extra ? "\nSouth" : "") + "\nContinue.", tables: [recovered])
    if spoken && grow {
        model.apply(window(final, streaming: true))
        let restored = ChatMessage(id: start.id, role: .assistant, text: final.text, tables: start.tables)
        model.apply(window(restored, streaming: false))
        #expect(!model.player.streaming && model.player.reading.text == initial + "\nContinue.")
        return
    }
    for _ in 0..<3 { model.apply(window(final, streaming: false)) }
    #expect(!model.player.streaming)
    if spoken {
        #expect(model.player.reading.text == initial)
    } else {
        let count = extra ? "2 rows" : "1 row"
        #expect(model.player.reading.text == "Table with 1 column and \(count).\nColumns: Path.\nNorth." + (extra ? "\nSouth." : "") + "\n\nContinue.")
    }
}

@Test(arguments: ["Path", "Path\nN", "Path\nNor", "North"])
@MainActor private func readingContinuityModelRejectsContradictoryTableFragments(_ fragment: String) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let header = NSRange(location: 0, length: 4), cell = NSRange(location: 5, length: 5)
    let good = try #require(TableLayout(headers: [header], rows: [[cell]]))
    let partial = try #require(TableLayout(headers: [], rows: [[NSRange(location: 0, length: fragment.utf16.count)]]))
    let initial = ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth", tables: [good])
    let cut = ChatMessage(id: "reply", role: .assistant, text: fragment, tables: [partial])
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.apply(window(cut, streaming: false))
    #expect(model.player.streaming && model.player.reading.text.isEmpty)
    let final = ChatMessage(id: "reply", role: .assistant, text: initial.text + "\nContinue.", tables: [good])
    model.apply(window(final, streaming: false))
    #expect(!model.player.streaming)
    #expect(model.player.reading.text == "Table with 1 column and 1 row.\nColumns: Path.\nNorth.\n\nContinue.")
}

@Test(arguments: ["South", "North"], [true, false])
@MainActor private func readingContinuityModelWaitsForAllObservedCells(_ value: String, newRow: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let header = NSRange(location: 0, length: 4), first = NSRange(location: 5, length: 5)
    let second = NSRange(location: 11, length: value.utf16.count)
    let initial = try #require(TableLayout(headers: [header], rows: [[first]]))
    let rows = [[first], [second]], columns = [[first, second]]
    let observed = newRow ? rows : columns
    let noHeader = try #require(TableLayout(headers: [], rows: [[header]] + observed))
    let wrong = try #require(TableLayout(headers: [header], rows: newRow ? columns : rows))
    let full = try #require(TableLayout(headers: [header], rows: observed))
    let start = ChatMessage(id: "reply", role: .assistant, text: "Path\nNorth", tables: [initial])
    func grown(_ layout: TableLayout) -> ChatMessage {
        ChatMessage(id: start.id, role: .assistant, text: start.text + "\n" + value, tables: [layout])
    }
    model.play(.message(target, start), from: window(start, streaming: true))
    for layout in [noHeader, initial] {
        model.apply(window(grown(layout), streaming: true))
        #expect(model.player.streaming && model.player.reading.text.isEmpty)
    }
    model.apply(window(grown(wrong), streaming: false))
    #expect(model.player.streaming && model.player.reading.text.isEmpty)
    model.apply(window(grown(full), streaming: false))
    #expect(!model.player.streaming)
    let expected = newRow ? "Table with 1 column and 2 rows.\nColumns: Path.\nNorth.\n\(value)."
        : "Table with 2 columns and 1 row.\nColumns: Path, Column 2.\nNorth. \(value)."
    #expect(model.player.reading.text == expected)
}

@Test(arguments: ["w", "ri", "A()", "write", "A()\nw"])
@MainActor private func readingContinuityModelRestoresAMarkedFragment(_ fragment: String) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let lines = ["A()", "write()"]
    let initial = try answer(lines, split: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    model.apply(try window(answer([fragment], split: false), streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "Start.")
    let tail = "Now write a brief comment about A() without changing it."
    let final = try answer(lines, split: true, after: tail)
    model.apply(window(final, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\n" + tail)
}

@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelProtectsAcceptedOrigins(streaming: Bool, link: Bool) throws {
    func capture(changed: Bool) throws -> ChatGPTAccess.Passage {
        let first = Node(id: "first", role: "AXStaticText", text: "Echo.")
        let second = Node(id: "second", role: "AXStaticText", text: "Echo.")
        let caption = Node(id: "link", role: "AXLink", children: [first])
        var fields = changed && !link ? [second, first] : [link && !changed ? caption : first, second]
        fields.append(Node(id: "code", role: "AXGroup", classes: ["CodeBlock-1"],
                           children: [Node(id: "sample", role: "AXStaticText", text: changed ? "x" : "x()")]))
        if streaming && changed { fields.append(Node(id: "tail", role: "AXStaticText", text: "Continue.")) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: streaming, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(changed: false)
    model.play(.message(target, initial.message), from: window(initial.message, streaming: streaming))
    model.player.toggle()
    model.player.seek(to: 0)
    let changed = try capture(changed: true)
    model.apply(window(changed.message, streaming: streaming))
    let marker = try #require(model.marker()?.0)
    let mapped = try #require(changed.geometry(for: marker.message))
    let active = mapped.runs.filter { $0.localRange(for: marker.word) != nil }
    if link {
        #expect(active.isEmpty)
    } else {
        #expect(active.map(\.sourceID) == ["first"])
    }
}

@Test(arguments: [false, true])
@MainActor private func readingContinuityModelAcceptsNewInlineBoundaries(retainSuffix: Bool) throws {
    func capture(_ leaves: [String]) throws -> ChatMessage {
        let segments = leaves.enumerated().map { index, text in
            let id = retainSuffix ? leaves.count - index - 1 : index
            return Node(id: "run-\(id)", role: "AXStaticText", text: text)
        }
        let line = Node(id: "line", role: "AXGroup", classes: ["Paragraph-1"], children: segments)
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [line])
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first?.message)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(["First words."])
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    model.apply(try window(capture(["First ", "words. Next."]), streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "First words. Next.")
    model.apply(try window(capture(["First words. Next. Last."]), streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "First words. Next. Last.")
}

@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelKeepsSurvivingOriginsReserved(attached: Bool, swap: Bool) throws {
    func capture(_ ids: [String], more: Bool) throws -> ChatGPTAccess.Passage {
        var fields = ids.map { Node(id: $0, role: "AXStaticText", text: "Echo.") }
        if more && attached { fields[1].text += " More." }
        if more && !attached { fields.append(Node(id: "end", role: "AXStaticText", text: "More.")) }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(["a", "b"], more: false)
    model.play(.message(target, initial.message), from: window(initial.message, streaming: true))
    model.player.toggle()
    model.player.seek(to: 0)
    for ids in [["b", swap ? "a" : "c"], ["a", "b"]] {
        let fresh = try capture(ids, more: true)
        model.apply(window(fresh.message, streaming: true))
        #expect(model.player.reading.text == "Echo.\nEcho." + (attached ? " " : "\n") + "More.")
        let marker = try #require(model.marker()?.0)
        let mapped = try #require(fresh.geometry(for: marker.message))
        let first = mapped.runs.filter { $0.localRange(for: marker.word) != nil }
        #expect(first.allSatisfy { $0.sourceID == "a" })
        if ids.first == "a" { #expect(first.count == 1) }
        let second = try #require(mapped.runs.first { $0.sourceID == "b" })
        #expect(second.messageOffset(for: 0) == 6)
        #expect(model.player.reading.offset(in: "reply", at: second.messageOffset(for: 0)) == 6)
        let last = (fresh.message.text as NSString).range(of: "More.")
        #expect(mapped.runs.contains { $0.localRange(for: last) != nil })
    }
}

@Test(arguments: 1..<9, [" ", "\t", "\u{a0}", "  "])
@MainActor private func readingContinuityModelSplitGrowingCode(at index: Int, separator: String) throws {
    let code = "let x = 1"
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try answer([code], split: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    let prefix = String(code.prefix(index))
    let suffix = code.dropFirst(index).replacingOccurrences(of: " ", with: separator) + "2"
    let incomplete = try answer([prefix], split: true, after: suffix + "\nContinue.")
    model.apply(window(incomplete, streaming: false))
    #expect(model.player.streaming && model.player.reading.text == "Start.")
    let restored = try answer([code + "2"], split: false, after: "Continue.")
    model.apply(window(restored, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "Start.\n\nContinue.")
}

// A rejected capture can still be the only scan where a new code role
// is visible. The next capture has fresh nodes with no surviving IDs.
@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelInterleavedRoles(table: Bool, replace: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let intro = table ? "Start.\nPath\nNorth" : "Start."
    let cell = table ? "North" : nil
    let base = table ? [] : ["A()", "B()"]
    let missing = table ? [] : ["A()"]
    let initial = try answer(base, split: false, intro: intro, cell: cell)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    let prefix = model.player.reading.text
    let marked = try answer(missing + ["secret()"], split: true, intro: intro)
    model.apply(window(marked, streaming: true))
    let unwrapped = try answer(base, split: false, intro: intro, after: "secret()\nContinue.", cell: cell)
    if replace {
        // Even a clean return to the original capture must not erase the
        // new evidence before the unmarked line comes back.
        model.apply(window(initial, streaming: true))
    }
    model.apply(window(unwrapped, streaming: false))
    #expect(model.player.streaming && model.player.reading.text == prefix)
    let recovered = try answer(base + ["secret()"], split: false, intro: intro, after: "Continue.", cell: cell)
    model.apply(window(recovered, streaming: false))
    #expect(!model.player.streaming && !model.player.reading.text.contains("secret()"))
    #expect(model.player.reading.text.hasSuffix("Continue."))
}

@Test @MainActor private func readingContinuityModelSeparatesRepeatedCodeAcrossProse() throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try answer(["A()", "B()"], split: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    let text = initial.text + "\nContinue.\nB()"
    let source = text as NSString
    for restored in [false, true] {
        let first = source.range(of: restored ? "A()\nB()" : "A()")
        let second = source.range(of: "B()", options: .backwards)
        let next = ChatMessage(id: initial.id, role: .assistant, text: text, codeRanges: [first, second])
        model.apply(window(next, streaming: false))
        #expect(model.player.streaming == !restored)
        #expect(model.player.reading.text == (restored ? "Start.\n\nContinue." : "Start."))
    }
}

@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelRemembersStopAcrossTableLoss(marked: Bool, final: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.policy = .stop
    model.tables.announceSize = true
    let intro = "Start.\nPath\nNorth"
    let start = try answer([], split: false, intro: intro, cell: "North")
    model.play(.message(target, start), from: window(start, streaming: true))
    model.player.toggle()
    let held = try answer(["sample()"], split: false, intro: intro)
    model.apply(window(held, streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "Start.")
    let restored = try answer(["sample()"], split: false, marked: marked ? 1 : 0,
                              intro: intro, after: "Continue.", cell: "North")
    model.apply(window(restored, streaming: !final))
    #expect(!model.player.streaming && model.player.reading.stoppedAtCode)
    #expect(model.player.reading.text == "Start.\n\nTable with 1 column and 1 row.\nColumns: Path.\nNorth.")
}

@Test(arguments: [true, false], [true, false])
@MainActor private func readingContinuityModelRestoresRowsBeforeCode(marked: Bool, final: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.policy = .stop
    model.tables.announceSize = true
    let intro = "Start.\nPath\nNorth"
    let start = try answer([], split: false, intro: intro, cell: "North")
    model.play(.message(target, start), from: window(start, streaming: true))
    model.player.toggle()

    // The disappearing row moves a real stop point inside the old table.
    let partial = try answer(["sample()"], split: false, intro: "Start.\nPath")
    let header = (partial.text as NSString).range(of: "Path")
    let table = try #require(TableLayout(headers: [header], rows: []))
    let held = ChatMessage(id: start.id, role: start.role, text: partial.text,
                           codeRanges: partial.codeRanges, tables: [table])
    model.apply(window(held, streaming: true))
    #expect(model.player.streaming && model.player.reading.text == "Start.")

    let restored = try answer(["sample()"], split: false, marked: marked ? 1 : 0,
                              intro: intro, after: "Continue.", cell: "North")
    model.apply(window(restored, streaming: !final))
    #expect(!model.player.streaming && model.player.reading.stoppedAtCode)
    #expect(model.player.reading.text == "Start.\n\nTable with 1 column and 1 row.\nColumns: Path.\nNorth.")
    let source = restored.text as NSString
    #expect(model.player.reading.offset(in: restored.id, at: source.range(of: "North").location) != nil)
    #expect(model.player.reading.offset(in: restored.id, at: source.range(of: "sample()").location) == nil)
}

@Test @MainActor private func readingContinuityModelKeepsLinkClicksDuringInlineMerges() throws {
    func capture(merged: Bool, tail: String) throws -> ChatGPTAccess.Passage {
        func text(_ id: String, _ value: String) -> Node {
            Node(id: id, role: "AXStaticText", text: value)
        }
        let link = Node(id: "wrapper", role: "AXLink", children: [text("guide", "Guide.")])
        let content = merged ? [text("body", "See Guide." + tail)]
            : [text("body", "See "), link, text("end", tail)]
        let line = Node(id: "line", role: "AXGroup", classes: ["Paragraph-1"], children: content)
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: [line])
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(merged: false, tail: "")
    model.play(.message(target, initial.message), from: window(initial.message, streaming: true))
    model.player.toggle()
    model.player.seek(to: 4)
    for (tail, streaming) in [(" More.", true), (" More. End.", false)] {
        let fresh = try capture(merged: true, tail: tail)
        model.apply(window(fresh.message, streaming: streaming))
        #expect(model.player.streaming == streaming && model.player.reading.text == "See Guide." + tail)
        let marker = try #require(model.marker()?.0)
        let mapped = try #require(fresh.geometry(for: marker.message))
        #expect(mapped.runs.allSatisfy { $0.localRange(for: marker.word) == nil || $0.isLink })
        #expect(mapped.runs.contains { NSLocationInRange(11, $0.range) && !$0.isLink })
    }
    let restored = try capture(merged: false, tail: " More. End.")
    model.apply(window(restored.message, streaming: false))
    let marker = try #require(model.marker()?.0)
    let mapped = try #require(restored.geometry(for: marker.message))
    #expect(mapped.runs.contains { $0.isLink && $0.localRange(for: marker.word) != nil })
}

@Test(arguments: [false, true], [false, true])
@MainActor private func readingContinuityModelPreservesParagraphSeparators(merged: Bool, code: Bool) throws {
    func capture(oneLeaf: Bool, more: Bool) throws -> ChatGPTAccess.Passage {
        func text(_ id: String, _ value: String) -> Node { Node(id: id, role: "AXStaticText", text: value) }
        let tail = more ? " More." : ""
        let link = Node(id: "wrapper", role: "AXLink", children: [text("link", "A")])
        var fields = oneLeaf ? [text("body", "See\nA\nNext." + tail)]
            : [text("body", "See"), link, text("end", "Next." + tail)]
        if code {
            fields.insert(Node(id: "sample", role: "AXGroup", classes: ["CodeBlock-1"],
                               children: [text("code", more ? "x" : "x()")]), at: 0)
        }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: fields)
        return try #require(Transcript(turns: [turn], streaming: true, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(oneLeaf: merged, more: false)
    model.play(.message(target, initial.message), from: window(initial.message, streaming: true))
    model.player.toggle()
    model.player.seek(to: 4)
    let fresh = try capture(oneLeaf: !merged, more: true)
    model.apply(window(fresh.message, streaming: false))
    #expect(!model.player.streaming && model.player.reading.text == "See\nA\nNext. More.")
    let marker = try #require(model.marker()?.0)
    #expect(marker.word == (fresh.message.text as NSString).range(of: "A"))
    let mapped = try #require(fresh.geometry(for: marker.message))
    #expect(mapped.runs.allSatisfy { $0.localRange(for: marker.word) == nil || $0.isLink })
    let last = (fresh.message.text as NSString).range(of: "More.")
    #expect(mapped.runs.contains { $0.localRange(for: last) != nil && !$0.isLink })
}

@Test(arguments: [false, true])
@MainActor private func readingContinuityModelTableFirstSeenWhileCodeIsUncertain(stillGenerating: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let lines = ["A()", "B()"]
    let initial = try answer(lines, split: false)
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    let partial = try answer(lines, split: true, marked: 1, after: "Path\nNorth", cell: "North")
    let flat = try answer(lines, split: true, after: "Path\nNorth")
    for reply in [partial, flat] {
        model.apply(window(reply, streaming: stillGenerating))
        #expect(model.player.streaming && model.player.reading.text == "Start.")
    }
    let final = try answer(lines, split: false, after: "Path\nNorth\nContinue.", cell: "North")
    model.apply(window(final, streaming: false))
    #expect(!model.player.streaming)
    #expect(model.player.reading.text == "Start.\n\nTable with 1 column and 1 row.\nColumns: Path.\nNorth.\n\nContinue.")
}

@Test(arguments: [false, true])
@MainActor private func readingContinuityModelKeepsSeparateTableIdentities(missingFirst: Bool) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let body = "Start.\nPath\nNorth\nAgain.\nPath\nNorth\nSouth"
    let text = body as NSString
    let first = try #require(TableLayout(headers: [text.range(of: "Path")], rows: [[text.range(of: "North")]]))
    let second = try #require(TableLayout(headers: [text.range(of: "Path", options: .backwards)],
                                         rows: [[text.range(of: "North", options: .backwards)], [text.range(of: "South")]]))
    func message(_ tables: [TableLayout], final: Bool = false) -> ChatMessage {
        ChatMessage(id: "reply", role: .assistant, text: body + (final ? "\nContinue." : ""), tables: tables)
    }
    let initial = message([first, second])
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    let prefix = model.player.reading.text
    let cut = ChatMessage(id: "reply", role: .assistant, text: String(body.dropLast(6)),
                          tables: [first, try #require(TableLayout(headers: [text.range(of: "Path", options: .backwards)],
                              rows: [[text.range(of: "North", options: .backwards)]]))])
    model.apply(window(cut, streaming: true))
    #expect(model.player.streaming && model.player.reading.text == prefix)
    for _ in 0..<2 {
        model.apply(window(message([missingFirst ? second : first]), streaming: false))
        #expect(model.player.streaming && model.player.reading.text == prefix)
    }
    model.apply(window(message([first, second], final: true), streaming: false))
    #expect(!model.player.streaming)
    #expect(model.player.reading.text == prefix + "\n\nTable with 1 column and 2 rows.\nColumns: Path.\nNorth.\nSouth.\n\nContinue.")
}

@Test(arguments: ["Cost\n$5", "Cost\nThree", "Path\nNorth"])
@MainActor private func readingContinuityModelAlternatingTables(_ secondText: String) throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    model.tables.announceSize = true
    let intro = "Start.\nPath\nNorth"
    let body = intro + "\nAgain.\n" + secondText
    let text = body as NSString
    let cells = secondText.components(separatedBy: "\n")
    let first = try #require(TableLayout(headers: [text.range(of: "Path")], rows: [[text.range(of: "North")]]))
    let second = try #require(TableLayout(headers: [text.range(of: cells[0], options: .backwards)],
                                         rows: [[text.range(of: cells[1], options: .backwards)]]))
    func message(_ text: String, _ tables: [TableLayout]) -> ChatMessage {
        ChatMessage(id: "reply", role: .assistant, text: text, tables: tables)
    }
    let initial = message(intro, [first])
    model.play(.message(target, initial), from: window(initial, streaming: true))
    model.player.toggle()
    for tables in [[second], [first]] {
        model.apply(window(message(body, tables), streaming: false))
        #expect(model.player.streaming && model.player.reading.text == "Start.")
    }
    model.apply(window(message(body + "\nContinue.", [first, second]), streaming: false))
    let introSpeech = "Start.\n\nTable with 1 column and 1 row.\nColumns: Path.\nNorth.\n\nAgain."
    let end = "\n\nTable with 1 column and 1 row.\nColumns: \(cells[0]).\n\(cells[1]).\n\nContinue."
    #expect(!model.player.streaming && model.player.reading.text == introSpeech + end)
}

@Test(arguments: [false, true], ["plain", "code", "link"])
@MainActor private func readingContinuityModelRetainsValidatedNodeReplacements(streaming: Bool, role: String) throws {
    func capture(_ ids: [String]) throws -> ChatGPTAccess.Passage {
        var leaves = zip(ids, ["First.", "Last."]).map { Node(id: $0, role: "AXStaticText", text: $1) }
        if ids.first == "a", role == "code" {
            leaves[1] = Node(id: "box", role: "AXGroup", classes: ["CodeBlock-1"], children: [leaves[1]])
        } else if ids.first == "a", role == "link" {
            leaves[1] = Node(id: "box", role: "AXLink", children: [leaves[1]])
        }
        let turn = Transcript.Blocks(id: "reply", role: .assistant, content: leaves)
        return try #require(Transcript(turns: [turn], streaming: streaming, pane: target).passages.first)
    }
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    let initial = try capture(["a", "b"]).message
    model.play(.message(target, initial), from: window(initial, streaming: streaming))
    model.player.toggle()
    model.player.seek(to: 0)
    let accepted = model.player.reading.text
    for ids in [["c", role == "plain" ? "d" : "b"], ["c"]] {
        let fresh = try capture(ids)
        model.apply(window(fresh.message, streaming: streaming))
        let marker = try #require(model.marker()?.0)
        let mapped = try #require(fresh.geometry(for: marker.message))
        let first = try #require(mapped.runs.first { $0.localRange(for: marker.word) != nil })
        #expect(first.sourceID == "c" && first.messageOffset(for: 0) == 0)
        #expect(model.player.reading.text == accepted)
    }
}
