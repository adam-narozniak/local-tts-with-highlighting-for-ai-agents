import AppKit
import ChatGPTAccess
import Observation
import ReaderCore

enum Speakers: String, CaseIterable {
    case both = "Both speakers", assistant = "Assistant only", user = "You only"

    func includes(_ role: ChatRole) -> Bool {
        self == .both || self == .assistant && role == .assistant || self == .user && role == .user
    }
}

@Observable @MainActor
final class AppModel {
    enum Source { case latest, message(ChatPane, ChatMessage), selection, conversation }
    private var reader: ChatReader?
    private let textLayout = TextLayoutAccess()
    private var panes: [ChatPane: ChatPresentation] = [:]
    private var readingPane: ChatPresentation?
    private let defaults: UserDefaults
    private var plan: ReadingPlan?
    private var current: [ChatMessage] { plan?.messages ?? [] }
    private var sourceIDs = Set<String>()
    private var monitoring: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var scrollRefresh = false
    private var pendingMessage: String?
    private var followSuspended = false
    var following: Bool { autoFollow && !followSuspended }
    private var pendingRequest = 0
    private var failures = 0
    private var mouseMonitor: Any?
    private var seekTask: Task<Void, Never>?
    @ObservationIgnored private lazy var seekCursor = SeekCursor(host: { [weak self] in self?.reader?.target }) { [weak self] point in
        guard let hit = await self?.seekTarget(at: point) else { return nil }
        return hit.target
    }
    let shortcuts: Shortcuts
    let updates: AppUpdates
    var settingsVisible = false
    private var visibleTarget: ChatTarget?
    // A nonactivating control or the menu may briefly make us frontmost.
    // Only keep the previous host in that case, never through Settings or an update dialog.
    private var focusedChat: ChatTarget? {
        let front = NSWorkspace.shared.frontmostApplication
        let ownsForegroundWindow = settingsVisible || NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
        if !ownsForegroundWindow, front?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return visibleTarget
        }
        return ChatTarget(front)
    }

    private var chatVisible: Bool {
        guard let reader else { return false }
        return focusedChat == reader.target
    }
    let player: Player
    var showMenu: (() -> Void)?
    var showSettings: (() -> Void)?
    var showAccessibilityGuide: (() -> Void)?
    var trusted = ChatReader.isTrusted
    var notice: String?
    var autoFollow: Bool {
        didSet {
            followSuspended = false
            defaults.set(autoFollow, forKey: "autoFollow")
        }
    }
    var inChat: Bool { didSet { defaults.set(inChat, forKey: "inChat") } }
    var showButtons: Bool { didSet { defaults.set(showButtons, forKey: "buttons") } }
    var seekGesture: SeekGesture { didSet { defaults.set(seekGesture.rawValue, forKey: "seekGesture") } }
    var highlight: HighlightStyle { didSet { highlight.save(to: defaults) } }
    var tables: TableOptions { didSet { defaults.set(try? JSONEncoder().encode(tables), forKey: "tables") } }
    var speedStep: Int { didSet { defaults.set(speedStep, forKey: "speedStepHundredths") } }
    var speedLabel: String { String(format: "%.2fx", player.rate) }
    var speakers: Speakers { didSet { defaults.set(speakers.rawValue, forKey: "speakers") } }
    var policy: CodePolicy { didSet { defaults.set(policy.rawValue, forKey: "code") } }

    init(defaults: UserDefaults = .standard, volume: Float = 1, directory: URL = Voice.directory,
         updates: AppUpdates? = nil) {
        self.defaults = defaults
        self.updates = updates ?? AppUpdates(defaults: defaults)
        player = Player(defaults: defaults, volume: volume, directory: directory)
        shortcuts = Shortcuts(defaults: defaults)
        defaults.register(defaults: ["autoFollow": true, "inChat": true, "buttons": true, "speedStepHundredths": 5])
        autoFollow = defaults.bool(forKey: "autoFollow")
        inChat = defaults.bool(forKey: "inChat")
        showButtons = defaults.bool(forKey: "buttons")
        speedStep = min(50, max(1, defaults.integer(forKey: "speedStepHundredths")))
        seekGesture = SeekGesture(rawValue: defaults.string(forKey: "seekGesture") ?? "") ?? .click
        highlight = HighlightStyle(defaults: defaults)
        tables = defaults.data(forKey: "tables").flatMap { try? JSONDecoder().decode(TableOptions.self, from: $0) } ?? TableOptions()
        if defaults.string(forKey: "speakers") == "ChatGPT only" {
            defaults.set(Speakers.assistant.rawValue, forKey: "speakers")
        }
        speakers = Speakers(rawValue: defaults.string(forKey: "speakers") ?? "") ?? .both
        let codePolicy = CodePolicy(rawValue: defaults.string(forKey: "code") ?? "") ?? .skip
        policy = codePolicy
        player.onPosition = { [weak self] in
            if let self, let pane = readingPane { requestLayout(for: pane) }
        }
        player.onFailure = { [weak self] error in self?.report(error) }
    }

    /// Refresh the complete window in one pass. Each button keeps its
    /// original pane even if the keyboard focus stays in the other chat.
    func apply(_ window: ChatWindowSnapshot) {
        let previousSession = readingPane?.snapshot.sessionID
        for (id, pane) in panes where window.panes[id] == nil {
            pane.close()
            panes.removeValue(forKey: id)
        }
        for (id, snapshot) in window.panes {
            if let pane = panes[id] {
                pane.snapshot = snapshot
                continue
            }
            let pane = ChatPresentation(id: id, snapshot: snapshot)
            panes[id] = pane
            pane.overlays.play = { [weak self, weak pane] messageID in
                guard let self, let pane, chatVisible, pendingMessage != messageID,
                      let message = pane.snapshot.messages.first(where: { $0.id == messageID }) else { return }
                if player.active && readingPane === pane && activeMessage == messageID { toggle() }
                else { read(.message(id, message)) }
            }
        }
        guard let pane = readingPane else { return }
        // Virtual timelines can replace every mounted row on a single scroll.
        // Fall back to overlap only when neither capture has a session key.
        let sameConversation = previousSession == pane.snapshot.sessionID
            && (previousSession != nil || pane.snapshot.messages.contains { sourceIDs.contains($0.id) })
        guard panes[pane.id] === pane, sameConversation else { stop(); return }
        plan?.refresh(in: pane.snapshot, player: player)
    }

    private func closePanes() {
        for pane in panes.values { pane.close() }
        panes.removeAll()
    }

    private var activeMessage: String? {
        guard player.active else { return nil }
        if let word = player.word, let source = player.reading.source(for: word) { return source.id }
        return current.first?.id
    }

    func start() {
        textLayout.prepare()
        shortcuts.perform = { [weak self] action in self?.perform(action) }
        monitoring = Task { await monitor() }
    }

    func shutdown() {
        monitoring?.cancel()
        discoveryTask?.cancel()
        closePanes()
        shortcuts.setActive(false)
        stop()
        textLayout.stop()
    }

    /// A reader owns the captured text, selection, and geometry for exactly
    /// one process. Switching chats invalidates even a paused or pending read.
    private func select(_ target: ChatTarget) -> ChatReader {
        if let reader, reader.target == target { return reader }
        visibleTarget = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        closePanes()
        scrollRefresh = false
        seekCursor.viewport = nil
        stop()
        failures = 0
        notice = nil
        let next = ChatReader(target: target)
        reader = next
        return next
    }

    /// Leaving both apps hides controls but preserves the reading and the
    /// target for menu commands. A direct app change also needs a fresh scan.
    func updateFocus(_ target: ChatTarget?) -> Bool {
        let entered = target != nil && target != visibleTarget
        if let target { _ = select(target) }
        visibleTarget = target
        return entered
    }

    private func monitor() async {
        var refresh = ContinuousClock.now
        while !Task.isCancelled {
            let entered = updateFocus(focusedChat)
            let visible = visibleTarget != nil
            let permission = ChatReader.isTrusted
            if trusted != permission {
                trusted = permission
                if !permission { stop() }
            }
            shortcuts.setActive(trusted && (visible || player.active))
            monitorSeeking(visible && player.active && trusted)
            if !visible || !trusted {
                for pane in panes.values { pane.hide() }
            } else {
                requestLayout()
            }
            // Long chats recycle offscreen rows. Discover newly exposed
            // messages after a scroll, without scanning on every wheel tick.
            let settled = !panes.values.contains { $0.scrolling.isTracking }
            let periodic = .now >= refresh && (settled || player.streaming)
            if trusted && (visible || player.streaming) && (entered || scrollRefresh && settled || periodic),
               discoveryTask == nil, pendingMessage == nil, let reader {
                scrollRefresh = false
                textLayout.prepare()
                discoveryTask = Task {
                    defer { if self.reader === reader { discoveryTask = nil } }
                    await refreshChat(using: reader)
                    guard !Task.isCancelled else { return }
                    requestLayout()
                }
                refresh = .now + (player.active ? .milliseconds(650) : .milliseconds(1350))
            }
            try? await Task.sleep(for: visible && trusted ? .milliseconds(100) : .milliseconds(250))
        }
    }

    private func scrollFrame(_ pane: ChatPresentation) {
        if pane === readingPane && pane.scrolling.isTracking { seekCursor.hide() }
        scrollRefresh = true
        requestLayout(for: pane, scrollFrame: true)
    }

    func toggleFollow() {
        if followSuspended { followSuspended = false }
        else { autoFollow.toggle() }
        requestLayout()
    }

    /// Observe clicks without consuming the chat's events. Only an active
    /// reading can provide a word to seek to, including while paused.
    private func monitorSeeking(_ enabled: Bool) {
        if !enabled || seekGesture == .off {
            guard let mouseMonitor else { return }
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
            seekTask?.cancel()
            seekCursor.hide()
            return
        }
        guard mouseMonitor == nil else { return }
        var click = WordClick()
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            guard let self, chatVisible else { return }
            if event.type == .mouseMoved {
                updateSeekCursor(at: event.cgEvent?.location)
                return
            }
            seekCursor.hide()
            guard let point = click.receive(event, gesture: seekGesture) else { return }
            requestSeek { await self.seekTarget(at: point)?.offset }
        }
    }

    private func updateSeekCursor(at location: CGPoint? = nil) {
        guard mouseMonitor != nil, player.active, readingPane?.scrolling.isTracking == false,
              NSEvent.pressedMouseButtons == 0, seekGesture.matches(NSEvent.modifierFlags),
              let point = location ?? CGEvent(source: nil)?.location else { seekCursor.hide(); return }
        seekCursor.update(at: point)
    }

    private func seekTarget(at point: CGPoint) async -> (offset: Int, target: SeekCursor.Target)? {
        let request = pendingRequest
        // A refresh during the hit test can move offsets in the source.
        // Translate with the same map that was sent for hit testing.
        let reading = player.reading
        guard let reader, let pane = readingPane, player.active,
              let hit = await reader.word(at: point, in: current, pane: pane.id),
              !Task.isCancelled, chatVisible, trusted, player.active, request == pendingRequest,
              let offset = reading.offset(in: hit.id, at: hit.offset) else { return nil }
        let target = hit.frame.map { SeekCursor.Target(word: $0, line: hit.line) } ?? .init(unmeasuredAt: point)
        return (offset, target)
    }

    @discardableResult
    func requestSeek(_ resolve: @escaping @MainActor () async -> Int?) -> Task<Void, Never> {
        seekTask?.cancel()
        let request = pendingRequest
        let task = Task {
            guard !Task.isCancelled, request == pendingRequest,
                  let offset = await resolve(), !Task.isCancelled, request == pendingRequest,
                  player.active else { return }
            followSuspended = false
            player.seek(to: offset)
            if player.state == .paused { player.toggle() }
            requestLayout()
        }
        seekTask = task
        return task
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func connect(isTrusted: Bool = ChatReader.isTrusted, openSettings: (() -> Void)? = nil) {
        // Open the floating drag-and-drop setup guide alongside System Settings
        // rather than triggering a competing modal Accessibility prompt.
        guard !isTrusted else { trusted = true; return }
        showAccessibilityGuide?()
        (openSettings ?? openAccessibilitySettings)()
    }

    private func report(_ message: String) {
        notice = message
        showMenu?()
    }

    private func perform(_ action: Shortcuts.Action) {
        switch action {
        case .latest: read(.latest)
        case .selection: read(.selection)
        case .toggle: toggle()
        case .stop: stop()
        case .faster: stepSpeed(1)
        case .slower: stepSpeed(-1)
        case .reset: player.rate = 1
        }
    }

    func stepSpeed(_ direction: Int) {
        let value = ((player.rate * 100).rounded() + Double(direction * speedStep)) / 100
        let rate = max(Player.speedRange.lowerBound, min(Player.speedRange.upperBound, value))
        if player.rate != rate { player.rate = rate }
    }

    func toggle() {
        if player.active {
            player.toggle()
            requestLayout()
        } else {
            read(.latest)
        }
    }

    func stop() {
        monitorSeeking(false)
        pendingRequest += 1
        pendingMessage = nil
        plan = nil
        sourceIDs = []
        player.stop()
        readingPane?.overlays.showControls(in: nil, model: self)
        readingPane?.overlays.hideHighlight()
        readingPane = nil
        seekCursor.viewport = nil
        requestLayout()
    }

    func read(_ source: Source) {
        guard trusted else { showMenu?(); return }
        guard let target = ChatTarget.forCommand(previous: reader?.target) else {
            report("Bring a supported chat window to the front.")
            return
        }
        let reader = select(target)
        pendingRequest += 1
        let request = pendingRequest
        notice = nil
        discoveryTask?.cancel()
        if case .message(_, let item) = source { pendingMessage = item.id }
        else { pendingMessage = nil }
        Task {
            defer {
                if request == pendingRequest {
                    pendingMessage = nil
                    requestLayout()
                }
            }
            do {
                let needsSelection: Bool
                if case .selection = source { needsSelection = true } else { needsSelection = false }
                let window = try await reader.snapshot(includeSelection: needsSelection)
                guard request == pendingRequest, acceptsCapture(from: reader) else { return }
                play(source, from: window)
            } catch {
                if request == pendingRequest, acceptsCapture(from: reader) { report(error.localizedDescription) }
            }
        }
    }

    /// Bind a menu command to one fresh transcript. A message button always
    /// takes precedence over keyboard focus, including a nonactivating click.
    func play(_ source: Source, from window: ChatWindowSnapshot) {
        let destination: ChatPane?
        switch source {
        case .message(let pane, _): destination = pane
        case .selection: destination = window.selectedPane
        case .latest, .conversation: destination = window.commandPane
        }
        apply(window)
        guard let destination, let pane = panes[destination] else {
            if case .selection = source { report("Select text in one chat message, then choose Read selection.") }
            else { report("Open the conversation you want to read.") }
            return
        }
        let snapshot = pane.snapshot
        let messages = snapshot.messages
        let selected: [ChatMessage]
        switch source {
        case .latest:
            guard let reply = messages.last(where: { $0.role == .assistant }) else {
                report("Open a conversation with an assistant reply.")
                return
            }
            selected = [reply]
        case .selection:
            guard let selection = snapshot.selection else {
                report("Select text in a chat message, then choose Read selection.")
                return
            }
            selected = [selection]
        case .message(_, let item):
            guard let match = messages.first(where: { $0.id == item.id && $0.role == item.role &&
                $0.text.utf16.starts(with: item.text.utf16) }) else {
                report("That message is no longer available.")
                return
            }
            selected = [match]
        case .conversation:
            selected = messages.filter { speakers.includes($0.role) }
        }
        let streaming = snapshot.isStreaming && selected.last?.role == .assistant && selected.last == messages.last
        start(selected, in: pane, streaming: streaming)
    }

    private func start(_ selected: [ChatMessage], in pane: ChatPresentation, streaming: Bool) {
        let next = ReadingPlan(messages: selected, policy: policy, tables: tables)
        let reading = next.reading(streaming: streaming)
        // A streaming reply can start with a skipped block or an unfinished
        // table. Stay ready for the first readable paragraph in that reply.
        let more = streaming && !reading.stoppedAtCode
        guard !reading.text.isEmpty || more else {
            report(reading.stoppedAtCode ? "This message begins with code. Change the code setting to read it." :
                "No readable messages for these settings.")
            return
        }
        // A click can start on the old reading after the new command
        // has requested its snapshot. Invalidate it on replacement too.
        seekTask?.cancel()
        seekCursor.hide()
        followSuspended = false
        plan = next
        if let previous = readingPane, previous !== pane {
            previous.overlays.showControls(in: nil, model: self)
            previous.overlays.hideHighlight()
            seekCursor.viewport = nil
        }
        readingPane = pane
        sourceIDs = Set(pane.snapshot.messages.map(\.id))
        player.load(reading, streaming: more)
        player.toggle()
        monitorSeeking(chatVisible && player.active && trusted)
    }

    // Focus can change between the start of an AX scan and the next
    // monitor tick. An unrelated foreground app still allows streaming.
    private func acceptsCapture(from source: ChatReader) -> Bool {
        guard reader === source, !Task.isCancelled else { return false }
        guard let active = ChatTarget.frontmost else { return true }
        return active == source.target
    }

    private func refreshChat(using reader: ChatReader) async {
        let request = pendingRequest
        let window: ChatWindowSnapshot
        do {
            window = try await reader.snapshot(includeSelection: false)
        } catch {
            guard request == pendingRequest, acceptsCapture(from: reader) else { return }
            failures += 1
            if failures >= 3 {
                closePanes()
                stop()
            }
            return
        }
        guard request == pendingRequest, acceptsCapture(from: reader) else { return }
        failures = 0
        apply(window)
    }

    private func requestLayout() {
        for pane in panes.values { requestLayout(for: pane) }
    }

    private func requestLayout(for pane: ChatPresentation, scrollFrame: Bool = false) {
        guard let reader, visibleTarget == reader.target, trusted, monitoring?.isCancelled == false else { return }
        pane.requestLayout(scrollFrame: scrollFrame) { [weak self, weak pane] in
            guard let self, let pane, chatVisible, trusted else { return }
            await drawLayout(using: reader, in: pane)
        }
    }

    func marker() -> (SpokenRange, String)? {
        let reading = player.reading
        guard inChat, let word = player.word, let source = reading.source(for: word),
              let message = current.first(where: { $0.id == source.id }) else { return nil }
        let sentence = player.sentence.flatMap { reading.source(for: $0) }
        let spoken = SpokenRange(message: message, word: source.range,
                                 sentence: sentence?.id == source.id ? sentence?.range : nil,
                                 follow: following && player.playing && readingPane?.scrolling.isTracking == false)
        let label = highlight.customWordText ? (message.text as NSString).substring(with: source.range) : ""
        return (spoken, label)
    }

    private func drawLayout(using reader: ChatReader, in pane: ChatPresentation) async {
        let request = pendingRequest
        let reading = readingPane === pane
        let scrolling = pane.scrolling
        let overlays = pane.overlays
        let position = player.word
        let marker = reading ? marker() : nil
        let gesture = scrolling.gesture
        let scroll = scrolling.phase
        let tracking = scroll != .idle
        let sample = await reader.layout(for: showButtons ? pane.snapshot.messages : [], spoken: marker?.0,
                                         scroll: scroll, in: pane.id)
        guard !Task.isCancelled, request == pendingRequest, chatVisible, trusted else { return }
        guard gesture == scrolling.gesture, tracking == scrolling.isTracking else { return }
        // The playing column and word may both change during an AX read.
        // Never install a cursor or controls from an obsolete sample.
        guard reading == (readingPane === pane), !reading || position == player.word else {
            requestLayout(for: pane, scrollFrame: true)
            return
        }
        guard let layout = sample else {
            if reading { seekCursor.viewport = nil }
            pane.hide()
            return
        }
        if reading {
            seekCursor.viewport = layout.viewport
            if mouseMonitor != nil { updateSeekCursor() }
        }
        scrolling.track(layout.viewport, anchors: layout.anchors, pointsToBottom: layout.pointsToBottom,
                        target: reader.target) {
            [weak self, weak pane] in
            if let pane { self?.scrollFrame(pane) }
        }
        overlays.showButtons(layout.anchors, active: reading ? activeMessage : nil, playing: player.playing,
                             viewport: layout.viewport, allowNarrow: reader.target.app.allowsNarrowButtons)
        guard reading else { return }
        overlays.showControls(in: player.active ? layout.viewport : nil, model: self, app: reader.target.app)
        if tracking && marker != nil && layout.word.isEmpty && autoFollow {
            followSuspended = true
        } else if followSuspended && !tracking && !layout.word.isEmpty {
            followSuspended = false
        }
        // Even opt-in lettering stays off while the transcript is moving.
        if inChat && player.active {
            let label = tracking ? "" : (marker?.1 ?? "")
            overlays.highlight(layout, text: label, style: highlight)
        } else {
            overlays.hideHighlight()
        }
    }
}
