import AppKit
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

@Test @MainActor func sideButtonsOverrideFocusAndClosingOnePanePreservesTheOther() throws {
    let suite = "LocalTTS.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // Give the player a catalog so it never starts the system speech
    // service on the main actor during these synchronous routing checks.
    let folder = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let voice = Voice(id: "af_heart", name: "Test", language: "en")
    try JSONEncoder().encode([voice]).write(to: folder.appending(path: "voices.json"))
    let model = AppModel(defaults: defaults, volume: 0, directory: folder)
    defer { model.shutdown() }
    // Identical message IDs in the two panes must never override the pane
    // selected by Play. Pause immediately before speech setup can run.
    let main = ChatMessage(id: "same", role: .assistant, text: "Main answer.")
    let side = ChatMessage(id: "same", role: .assistant, text: "Side answer.")
    let prompt = ChatMessage(id: "question", role: .user, text: "Question.")
    let selected = ChatMessage(id: "selected", role: .selection, text: "Side")
    let left = ChatSnapshot(messages: [main], selection: nil, isStreaming: false)
    let right = ChatSnapshot(messages: [prompt, side], selection: selected, isStreaming: false)
    let tab = ChatPane.side("right")
    let both: [ChatPane: ChatSnapshot] = [.main: left, tab: right]
    let window = ChatWindowSnapshot(panes: both, focused: .main)
    let closed = ChatWindowSnapshot(panes: [.main: left], focused: .main)
    func play(_ source: AppModel.Source, in snapshot: ChatWindowSnapshot) {
        model.play(source, from: snapshot)
        model.player.toggle()
    }
    let empty = ChatSnapshot(messages: [], selection: nil, isStreaming: false)
    let newChat = ChatWindowSnapshot(panes: [.main: left, tab: empty], focused: tab)
    for command in [AppModel.Source.latest, .conversation] {
        model.notice = nil
        model.play(command, from: newChat)
        #expect(model.player.state == .idle && model.notice != nil)
    }
    play(.message(tab, side), in: window)
    #expect(model.player.reading.text == side.text)
    #expect(model.player.state == .paused)
    model.apply(closed)
    #expect(model.player.state == .idle)
    play(.selection, in: window)
    #expect(model.player.reading.text == selected.text)
    play(.conversation, in: ChatWindowSnapshot(panes: both, focused: tab))
    #expect(model.player.reading.text.contains(side.text))
    #expect(model.player.reading.text.contains(prompt.text))
    #expect(!model.player.reading.text.contains(main.text))
    play(.latest, in: window)
    #expect(model.player.reading.text == main.text)
    model.apply(closed)
    #expect(model.player.state == .paused)
    model.play(.message(tab, side), from: closed)
    #expect(model.player.reading.text == main.text && model.player.state == .paused)
    #expect(model.notice != nil)
}

@Test @MainActor func openCodeSessionOutlivesItsMountedRowsButNotASessionSwitch() throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    func window(_ session: String?, _ id: String) -> ChatWindowSnapshot {
        let reply = ChatMessage(id: id, role: .assistant, text: "A sample sentence.")
        let snapshot = ChatSnapshot(messages: [reply], selection: nil, isStreaming: false, sessionID: session)
        return ChatWindowSnapshot(panes: [.main: snapshot], focused: .main)
    }
    let initial = window("123:scroll-one", "first")
    model.play(.latest, from: initial)
    model.player.toggle()
    model.apply(window("123:scroll-one", "last"))
    #expect(model.player.state == .paused)
    let word = try #require(model.player.reading.words.first)
    #expect(model.player.reading.source(for: word)?.id == "first")
    model.apply(initial)
    #expect(model.player.state == .paused)
    model.apply(window("123:scroll-two", "first"))
    #expect(model.player.state == .idle)

    model.play(.latest, from: window(nil, "first"))
    model.player.toggle()
    model.apply(window(nil, "last"))
    #expect(model.player.state == .idle)
}

@Test @MainActor func openCodeKeepsAnUnmountedStreamUntilCompletionOrSessionChange() throws {
    let (model, cleanup) = try silentPlaybackModel()
    defer { cleanup() }
    func window(_ id: String, _ text: String, busy: Bool = true, session: String = "one") -> ChatWindowSnapshot {
        let reply = ChatMessage(id: id, role: .assistant, text: text)
        let snapshot = ChatSnapshot(messages: [reply], selection: nil, isStreaming: busy, sessionID: session)
        return ChatWindowSnapshot(panes: [.main: snapshot], focused: .main)
    }
    let initial = window("reply", "The first line. An unfinished")
    let older = window("old", "Earlier response.")
    model.play(.latest, from: initial)
    model.player.toggle()
    model.apply(older)
    #expect(model.player.streaming)
    let pending = ChatSnapshot(messages: [], selection: nil, isStreaming: false,
                               sessionID: "one", sessionIsGenerating: true)
    model.apply(ChatWindowSnapshot(panes: [.main: pending], focused: .main))
    #expect(model.player.streaming)
    let final = "The first line. An unfinished sentence ends here."
    model.apply(window("reply", final, busy: false))
    #expect(!model.player.streaming)
    #expect(model.player.reading.text == final)

    model.play(.latest, from: initial)
    model.player.toggle()
    model.apply(older)
    model.apply(window("old", "Earlier response.", busy: false))
    #expect(!model.player.streaming)

    model.play(.latest, from: initial)
    model.player.toggle()
    model.apply(window("old", "New session.", session: "two"))
    #expect(model.player.state == .idle)
}
