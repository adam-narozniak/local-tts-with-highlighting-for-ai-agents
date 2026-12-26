import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

// AppKit can report the final frame while WindowServer is still scaling
// the panel. Query only the test process's own window IDs, without pixels.
private struct Presentation: Equatable {
    let frame: CGRect
    let opacity: Double

    func screen(_ box: CGRect) -> CGRect {
        CGRect(x: frame.minX + box.minX, y: frame.maxY - box.maxY,
               width: box.width, height: box.height)
    }

    static func read(_ id: CGWindowID) throws -> Self? {
        let list = try #require(CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])
        guard let info = list.first else { return nil }
        let bounds = try #require(info[kCGWindowBounds as String] as? NSDictionary)
        let frame = try #require(CGRect(dictionaryRepresentation: bounds))
        let opacity = try #require(info[kCGWindowAlpha as String] as? Double)
        return Self(frame: frame, opacity: opacity)
    }
}

@Test @MainActor func chatOverlaysStayAlignedFromFirstFrameUntilDismissal() async throws {
    let app = NSApplication.shared
    let suite = "LocalTTS.tests.overlays.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(defaults: defaults, volume: 0)
    let existing = Set(app.windows)
    let overlays = ChatOverlays()
    defer { overlays.hide() }

    // Order the real panels entirely to the left of every attached display.
    let left = try #require(NSScreen.screens.map(\.frame.minX).min()).rounded(.down)
    let viewport = CGRect(x: left - 1400, y: -715, width: 897, height: 650)
    let line = CGRect(x: viewport.minX + 72, y: viewport.minY + 128, width: 754, height: 18)
    let first = CGRect(origin: line.origin, size: CGSize(width: 27, height: 18))

    @discardableResult
    func show(_ area: CGRect, anchor: CGRect, word: CGRect, lines: [CGRect], samples: Int) async throws -> [CGWindowID] {
        overlays.showControls(in: area, model: model)
        overlays.showButtons(["reply": anchor], viewport: area)
        overlays.highlight(OverlayLayout(viewport: area, anchors: [:], word: [word], sentence: lines))
        CATransaction.flush()

        let windows = app.windows.filter { $0.isVisible && !existing.contains($0) }
        let bar = try #require(windows.first { $0.contentView is NSHostingView<Transport> })
        let button = try #require(windows.first { $0.contentView is MessageButton })
        let marker = try #require(windows.first { $0.contentView is HighlightView })
        let ink = try #require(marker.contentView as? HighlightView)
        let barFrame = try #require(TransportLayout.frame(in: area))
        let buttonFrame = try #require(MessageButton.frame(for: anchor, in: area))
        let targets = [("bar", bar, barFrame), ("button", button, buttonFrame), ("highlight", marker, area)]
        let ids = try targets.map { try #require(CGWindowID(exactly: $0.1.windowNumber)) }
        for (name, panel, _) in targets {
            #expect(panel.animationBehavior == .none, "\(name) must also stay fixed when Reduce Motion is off")
        }
        let shown = try #require(try Presentation.read(CGWindowID(marker.windowNumber)))
        #expect(ink.words.map(shown.screen) == [word])
        #expect(ink.sentences.map(shown.screen) == lines)

        // Sample immediately and throughout the default ~250 ms zoom.
        // Report the first bad frame per panel, including transient dropouts.
        var failed = Set<CGWindowID>()
        for tick in 0..<samples {
            if tick > 0 { try await Task.sleep(for: .milliseconds(8)) }
            for (id, (name, _, frame)) in zip(ids, targets) where !failed.contains(id) {
                let actual = try Presentation.read(id)
                let expected = Presentation(frame: frame, opacity: 1)
                if actual != expected {
                    #expect(actual == expected, "\(name) at sample \(tick)")
                    failed.insert(id)
                }
            }
        }
        return ids
    }

    func dismiss(_ ids: [CGWindowID]) async throws {
        overlays.hide()
        CATransaction.flush()
        // Allow one compositor update. A closing fade leaves stale panels
        // visible under a new word or message for several more frames.
        try await Task.sleep(for: .milliseconds(32))
        for id in ids {
            let residual = try Presentation.read(id)
            #expect(residual == nil, "Dismissed panel \(id) still visible")
        }
    }

    let wrapped = [line, line.offsetBy(dx: 0, dy: 23), line.offsetBy(dx: 0, dy: 46)]
    // Advance a short word during the opening animation interval.
    try await show(viewport, anchor: line, word: first, lines: wrapped, samples: 7)
    try await show(viewport, anchor: line, word: first.offsetBy(dx: 30, dy: 0), lines: wrapped, samples: 27)
    let next = first.offsetBy(dx: 42, dy: 23)
    try await show(viewport, anchor: line, word: next, lines: wrapped, samples: 3)
    // The button and marker scroll together while the bar stays fixed.
    let scrolled = wrapped.map { $0.offsetBy(dx: 0, dy: -45) }
    let shifted = next.offsetBy(dx: 0, dy: -45)
    try await show(viewport, anchor: scrolled[0], word: shifted, lines: scrolled, samples: 5)
    // Keep the word stationary while the surrounding lines disappear.
    let middle = scrolled[1]
    let ids = try await show(viewport, anchor: middle, word: shifted, lines: [middle], samples: 5)

    // Drive the real scroll scheduler and check the previous presentation
    // before each new frame. A stale frame can pass a final-position test.
    let tracking = ScrollTracking()
    defer { tracking.stop() }
    let markerID = try #require(ids.last)
    let marker = try #require(app.window(withWindowNumber: Int(markerID)))
    let ink = try #require(marker.contentView as? HighlightView)
    let steps: [CGFloat] = [0, -2, -6, -12, -20, -29, -41, -52, -60, -65, -68, -69, -67, -63, -57, -52]
    var tick = 0
    var ended = false
    var previous: Presentation?
    tracking.track(viewport) {
        if let previous {
            let frame = try? Presentation.read(markerID)
            #expect(frame == previous, "Previous marker at display tick \(tick)")
        }
        guard tracking.isTracking else { ended = true; return }
        guard tick < steps.count else { return }
        let rows = wrapped.map { $0.offsetBy(dx: 0, dy: steps[tick]) }
        let word = first.offsetBy(dx: CGFloat((tick / 3) * 34), dy: steps[tick] + (tick >= 9 ? 23 : 0))
        overlays.highlight(OverlayLayout(viewport: viewport, anchors: [:], word: [word], sentence: rows))
        CATransaction.flush()
        let expected = Presentation(frame: viewport, opacity: 1)
        let actual = try? Presentation.read(markerID)
        #expect(actual == expected, "Highlight panel at display tick \(tick)")
        #expect(ink.words.map(expected.screen) == [word])
        #expect(ink.sentences.map(expected.screen) == rows)
        previous = expected
        tick += 1
        // Momentum keeps the gesture active without forcing extra paints.
        if tick < steps.count { tracking.didScroll() }
    }
    let before = tracking.gesture
    for _ in 0..<8 { tracking.didScroll() }
    #expect(tick == 1)
    #expect(tracking.gesture == before + 1)
    let deadline = ContinuousClock.now + .seconds(3)
    while !ended && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(tick == steps.count)
    #expect(ended)
    #expect(!tracking.isTracking)
    #expect(tracking.gesture == before + 1)
    tracking.stop()
    try await dismiss(ids)

    // Reopen immediately with a compact bar, a smaller button and new text.
    let narrow = CGRect(origin: viewport.origin, size: CGSize(width: 300, height: 500))
    let short = CGRect(x: narrow.minX + 27, y: narrow.minY + 72, width: 220, height: 17)
    let last = CGRect(x: short.minX + 105, y: short.minY, width: 40, height: short.height)
    let reopened = try await show(narrow, anchor: short, word: last, lines: [short], samples: 34)
    try await dismiss(reopened)
}

@Test @MainActor func listTransitionsKeepTheClickThroughPanelStationary() throws {
    let app = NSApplication.shared
    let existing = Set(app.windows)
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let pane = CGRect(x: left - 800, y: 80, width: 540, height: 480)
    let first = CGRect(x: pane.minX + 52, y: pane.minY + 70, width: 370, height: 18)
    let next = CGRect(x: first.minX + 28, y: first.minY + 90, width: 152, height: 18)
    var panelID: CGWindowID?
    // Include a missing word measurement between sentences. Ordering the
    // panel out and back in can also reset the host's cursor.
    for row in [first, next, nil, first, next] {
        let word = row.map { [CGRect(origin: $0.origin, size: CGSize(width: 32, height: 18))] } ?? []
        let lines = row.map { [$0] } ?? []
        overlays.highlight(OverlayLayout(viewport: pane, anchors: [:], word: word, sentence: lines))
        CATransaction.flush()
        let panel = try #require(app.windows.first {
            $0.isVisible && !existing.contains($0) && $0.contentView is HighlightView
        })
        let id = CGWindowID(panel.windowNumber)
        if panelID == nil { panelID = id }
        #expect(id == panelID)
        #expect(panel.ignoresMouseEvents)
        let shown = try #require(try Presentation.read(id))
        #expect(shown.frame == pane)
        let ink = try #require(panel.contentView as? HighlightView)
        #expect(ink.words.map(shown.screen) == word)
        #expect(ink.sentences.map(shown.screen) == lines)
    }
    overlays.hideHighlight()
    let id = try #require(panelID)
    #expect(app.window(withWindowNumber: Int(id))?.isVisible != true)
}

@Test @MainActor func scrollTrackingUsesTheDisplayContainingTheChat() throws {
    let top = try #require(NSScreen.screens.first).frame.maxY
    for screen in NSScreen.screens {
        let frame = screen.frame
        let viewport = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        #expect(ChatOverlays.screen(for: viewport) == screen)
    }
}

@Test @MainActor func messageMovementStartsDisplayTrackingWithoutWheelInput() throws {
    _ = NSApplication.shared
    let screen = try #require(NSScreen.screens.first)
    let viewport = CGRect(origin: .zero, size: screen.frame.size)
    let line = CGRect(x: 150, y: 170, width: 120, height: 18)
    let tracking = ScrollTracking()
    defer { tracking.stop() }
    var requests = 0
    func update(_ y: CGFloat) {
        tracking.track(viewport, anchors: ["reply": line.offsetBy(dx: 0, dy: y)]) { requests += 1 }
    }
    update(0)
    update(1)
    #expect(requests == 0)
    update(-20)
    #expect(tracking.phase == .direct)
    #expect(requests == 1)
    update(-40)
    #expect(requests == 1)
    tracking.stop()
    update(0)
    #expect(!tracking.isTracking)
}

@Test @MainActor func antigravityPlayScrollsOutWithTheFirstLineInBothPanes() throws {
    let app = NSApplication.shared
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let area = CGRect(x: left - 1400, y: 113, width: 320, height: 210)
    let layout = MessageAnchors(viewport: area, column: area.insetBy(dx: 16, dy: 0))
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let reply = ChatMessage(id: "narrow-reply", role: .assistant, text: "First line.\nLast line.")
    for pane in [ChatPane.main, .side("side")] {
        var scrolling = ScrollingButtons()
        for offset: CGFloat in [24, 7, 5, 0, -1, -30, -1, 0, 5, 7, 24] {
            let first = CGRect(x: area.minX + 24, y: area.minY + offset, width: 9, height: 18)
            let last = first.offsetBy(dx: 96, dy: 168)
            let measured = scrolling.positions(in: [reply], layout: layout) { _ in first }
            var rows = try #require(measured)
            if pane.canAnchorLastLine(in: .antigravity) {
                rows = layout.includingClippedTurn(rows, messages: [reply], first: { _ in first }, last: { _ in last })
            }
            overlays.showButtons(rows, viewport: area, allowNarrow: ChatApp.antigravity.allowsNarrowButtons)
            CATransaction.flush()
            let panels = app.windows.filter {
                $0.isVisible && ($0.contentView as? MessageButton)?.identifier?.rawValue == reply.id
            }
            let expected = MessageButton.frame(for: first.offsetBy(dx: -8, dy: 0), in: area, allowNarrow: true)
            #expect(panels.count == (expected == nil ? 0 : 1))
            if let expected {
                let panel = try #require(panels.first)
                let actual = try Presentation.read(CGWindowID(panel.windowNumber))?.frame
                #expect(actual == expected)
            }
        }
    }
}

@Test @MainActor func hermesPlayScrollsOutWithTheFirstLineInBothPanes() throws {
    let app = NSApplication.shared
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let area = CGRect(x: left - 1400, y: 84, width: 360, height: 220)
    let layout = MessageAnchors(viewport: area, column: area.insetBy(dx: 24, dy: 0))
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let reply = ChatMessage(id: "hermes-reply", role: .assistant, text: "First line.\nLast line.")
    for pane in [ChatPane.main, .side("hermes-side")] {
        var scrolling = ScrollingButtons()
        for offset: CGFloat in [24, 7, 5, 0, -1, -30, -1, 0, 5, 7, 24] {
            let first = CGRect(x: area.minX + 24, y: area.minY + offset, width: 9, height: 18)
            let last = first.offsetBy(dx: 96, dy: 168)
            let measured = scrolling.positions(in: [reply], layout: layout) { _ in first }
            var rows = try #require(measured)
            if pane.canAnchorLastLine(in: .hermes) {
                rows = layout.includingClippedTurn(rows, messages: [reply], first: { _ in first }, last: { _ in last })
            }
            overlays.showButtons(rows, viewport: area, allowNarrow: ChatApp.hermes.allowsNarrowButtons)
            CATransaction.flush()
            let panels = app.windows.filter {
                $0.isVisible && ($0.contentView as? MessageButton)?.identifier?.rawValue == reply.id
            }
            let expected = MessageButton.frame(for: first, in: area, allowNarrow: true)
            #expect(panels.count == (expected == nil ? 0 : 1))
            if let expected {
                let panel = try #require(panels.first)
                let actual = try Presentation.read(CGWindowID(panel.windowNumber))?.frame
                #expect(actual == expected)
            }
        }
    }
}

@Test @MainActor func playPauseAndResumeKeepTheSameButtonAndHitTarget() throws {
    let app = NSApplication.shared
    let existing = Set(app.windows)
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let area = CGRect(x: left - 1400, y: -715, width: 897, height: 650)
    let line = CGRect(x: area.minX + 72, y: area.minY + 340, width: 130, height: 18)
    var pressed: [String] = []
    overlays.play = { pressed.append($0) }
    overlays.showButtons(["reply": line], viewport: area)
    let panel = try #require(app.windows.first {
        !existing.contains($0) && $0.isVisible && $0.contentView is MessageButton
    })
    let button = try #require(panel.contentView as? MessageButton)
    let id = CGWindowID(panel.windowNumber)
    let target = try #require(MessageButton.frame(for: line, in: area))
    for (index, label) in ["Read this message", "Pause", "Resume", "Pause", "Read this message"].enumerated() {
        var anchor = line
        anchor.size.height -= CGFloat(index % 2)
        anchor.size.width += CGFloat(index * 10)
        overlays.showButtons(["reply": anchor], active: label == "Read this message" ? nil : "reply",
                             playing: label == "Pause", viewport: area)
        CATransaction.flush()
        let shown = try Presentation.read(id)
        #expect(shown == Presentation(frame: target, opacity: 1))
        #expect(button.accessibilityFrame() == panel.frame)
        #expect(button.accessibilityLabel() == label)
        // Native mouse tracking is exercised in a separate process. Avoid
        // performClick's nested event loop during the speech tests.
        let sent = button.sendAction(button.action, to: button.target)
        #expect(sent)
        #expect(pressed == Array(repeating: "reply", count: index + 1))
    }
}

// Relative time (ms) and text displacement (pt) observed during a physical
// mouse-wheel scroll. Preserve the pauses and renderer updates between
// notches. No message content, locations, IDs or device information.
private let wheelTrace: [(ms: Int, dy: CGFloat)] = [
    (0, 0), (17, 0), (38, 0), (55, 0), (71, -1), (88, -1), (105, -2), (122, -4),
    (133, -6), (150, -8), (170, -11), (187, -14), (204, -16), (216, -18), (236, -20),
    (256, -22), (266, -23), (283, -24), (300, -25), (319, -26), (340, -26), (353, -26),
    (370, -26), (386, -26), (403, -26), (420, -26), (436, -26), (453, -26), (466, -26),
    (888, -26), (900, -26), (922, -27), (938, -27), (955, -29), (971, -31), (987, -37),
    (1000, -37), (1016, -60), (1036, -77), (1050, -97), (1066, -118), (1083, -137),
    (1105, -153), (1117, -165), (1138, -173), (1156, -176), (1171, -177), (1187, -177)
]

@Test @MainActor func messageButtonsFollowWheelMotionWithAndWithoutPlayback() throws {
    let app = NSApplication.shared
    let existing = Set(app.windows)
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let area = CGRect(x: left - 1400, y: -715, width: 897, height: 650)
    let message = ChatMessage(id: "reply", role: .assistant, text: "One two three")
    let question = ChatMessage(id: "question", role: .user, text: "Question")
    let column = CGRect(x: area.minX + 72, y: area.minY, width: 720, height: area.height)
    let buttonsLayout = MessageAnchors(viewport: area, column: column)
    for reading in [true, false] {
        var alignment = ScrollAlignment()
        var group = ScrollingButtons()
        var previousY = CGFloat.infinity
        var adjusted = false
        for (index, frame) in wheelTrace.enumerated() {
            let line = CGRect(x: area.minX + 72, y: area.minY + 340 + frame.dy, width: 130, height: 18)
            let other = line.offsetBy(dx: 0, dy: -100)
            let word = (frame.ms / 175) % 3
            let spoken = SpokenRange(message: message, word: NSRange(location: word * 4, length: 3),
                                     sentence: NSRange(location: 0, length: 13), follow: false)
            let rows = group.positions(in: [question, message], layout: buttonsLayout) {
                $0.id == message.id ? line : other
            }
            let layout = OverlayLayout(viewport: area, anchors: try #require(rows),
                                       word: reading ? [CGRect(x: line.minX + CGFloat(word) * 40, y: line.minY,
                                                               width: 30, height: 18)] : [],
                                       sentence: reading ? [line] : [])
            let phase = ScrollPhase.wheel(timestamp: Double(frame.ms) / 1000, interval: 1.0 / 60)
            let result = alignment.present(layout, spoken: reading ? spoken : nil, scroll: phase)
            let anchor = try #require(result.anchors["reply"])
            #expect(anchor.minY <= previousY, "Backward motion at sample \(index)")
            previousY = anchor.minY
            if anchor != line { adjusted = true }
            let playing = reading && frame.ms < 700
            overlays.showButtons(result.anchors, active: reading ? "reply" : nil, playing: playing, viewport: area)
            if reading { overlays.highlight(result) } else { overlays.hideHighlight() }
            CATransaction.flush()

            let windows = app.windows.filter { $0.isVisible && !existing.contains($0) }
            let buttons = windows.compactMap { $0.contentView as? MessageButton }
            #expect(buttons.count == 2)
            for button in buttons {
                let key = try #require(button.identifier?.rawValue)
                let panel = try #require(button.window)
                let position = try #require(try Presentation.read(CGWindowID(panel.windowNumber)))
                let y = anchor.midY - (key == "reply" ? 0 : 100)
                #expect(position.frame.midY == y, "Button at sample \(index)")
                #expect(button.accessibilityFrame() == panel.frame)
                #expect(button.accessibilityLabel() == (key == "reply" && reading
                    ? (playing ? "Pause" : "Resume") : "Read this message"))
            }
            if reading {
                let marker = try #require(windows.first { $0.contentView is HighlightView })
                let position = try #require(try Presentation.read(CGWindowID(marker.windowNumber)))
                let ink = try #require(marker.contentView as? HighlightView)
                let word = try #require(ink.words.first)
                #expect(position.frame == area)
                #expect(position.screen(word).midY == anchor.midY)
            }
        }
        #expect(adjusted, "Exercise moving targets even without a current word")
    }
}

@Test @MainActor func bottomBounceFollowsRecordedTextWhenAccessibilityStops() throws {
    let app = NSApplication.shared
    let existing = Set(app.windows)
    let overlays = ChatOverlays()
    defer { overlays.hide() }
    let left = try #require(NSScreen.screens.map(\.frame.minX).min())
    let area = CGRect(x: left - 1400, y: -715, width: 897, height: 650)
    let line = CGRect(x: area.minX + 72, y: area.minY + 340, width: 130, height: 18)
    let raw = OverlayLayout(viewport: area, anchors: ["reply": line], word: [line], sentence: [line],
                            pointsToBottom: 0)
    var alignment = ScrollAlignment()
    var bounce = BottomBounce()
    // Reconstructed input, including a partial final step and simultaneous
    // release and momentum. Expected text movement was measured separately
    // from a 60 Hz recording. Only relative time and displacement are kept.
    bounce.measure(pointsToBottom: 194)
    bounce.observe(deltaY: -90, phase: .began, momentum: [], time: 0)
    bounce.measure(pointsToBottom: 104)
    bounce.observe(deltaY: -90, phase: .changed, momentum: [], time: 1.0 / 60)
    bounce.measure(pointsToBottom: 14)
    let start = 2.0 / 60
    bounce.observe(deltaY: 0, phase: .ended, momentum: [], time: start)
    bounce.observe(deltaY: -34, phase: [], momentum: .began, time: start)
    bounce.measure(pointsToBottom: 14) // an in-flight read from before the crossing
    let path: [(Int, CGFloat)] = [
        (0, 0), (16, -23), (33, -37), (50, -45), (66, -49), (83, -49), (100, -48),
        (116, -45), (133, -42), (150, -38), (166, -35), (183, -31), (200, -27),
        (216, -24), (233, -21), (266, -16), (283, -14), (300, -12), (316, -10),
        (333, -9), (350, -7), (366, -6), (383, -5)
    ]
    for (ms, dy) in path {
        let time = start + Double(ms) / 1000
        bounce.measure(pointsToBottom: 0)
        if ms > 0 { bounce.observe(deltaY: -22, phase: [], momentum: .changed, time: time) }
        let phase = ScrollPhase.bounce(offsetY: bounce.offset(at: time))
        let layout = alignment.present(raw, spoken: nil, scroll: phase)
        overlays.showButtons(layout.anchors, active: "reply", playing: ms < 150, viewport: area)
        overlays.highlight(layout)
        CATransaction.flush()
        let windows = app.windows.filter { $0.isVisible && !existing.contains($0) }
        #expect(windows.count == 2)
        for window in windows {
            let position = try #require(try Presentation.read(CGWindowID(window.windowNumber)))
            let center: CGFloat
            if let ink = window.contentView as? HighlightView {
                let word = try #require(ink.words.first)
                #expect(position.frame == area)
                center = position.screen(word).midY
            } else {
                let button = try #require(window.contentView as? MessageButton)
                #expect(button.accessibilityFrame() == window.frame)
                center = position.frame.midY
            }
            #expect(abs(center - line.midY - dy) <= 1, "Error at \(ms) ms")
        }
    }
    #expect(bounce.offset(at: start + 0.8) == 0)
}
