import AppKit
import CoreText
import ReaderCore
import SwiftUI
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewAntigravity() async throws {
    try await renderAgentChat(.antigravity, filename: "Antigravity.png")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewClaude() async throws {
    try await renderAgentChat(.claude, filename: "Claude.png", title: "Claude  /  Code",
                              background: NSColor(rgb: 0xfaf9f5), bubbleColor: NSColor(rgb: 0xf0eee6))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewOpenCode() async throws {
    try await renderAgentChat(.openCode, filename: "OpenCode.png", title: "OpenCode  /  Session",
                              background: NSColor(rgb: 0xfdfdfc), bubbleColor: NSColor(rgb: 0xf3f3f1))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewDevin() async throws {
    try await renderAgentChat(.devin, filename: "Devin.png", title: "Devin",
                              bubbleColor: NSColor(rgb: 0xebf3ff))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewT3Code() async throws {
    try await renderAgentChat(.t3Code, filename: "T3Code.png", title: "T3 Code",
                              background: NSColor(rgb: 0xfafafa), bubbleColor: NSColor(rgb: 0xeeeeef))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewCursor() async throws {
    try await renderAgentChat(.cursor, filename: "Cursor.png", title: "Cursor",
                              background: NSColor(rgb: 0xfcfcfc), bubbleColor: NSColor(rgb: 0xf0f0ef))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewKiro() async throws {
    try await renderAgentChat(.kiro, filename: "Kiro.png",
                              bubbleColor: NSColor(rgb: 0xf1edfa))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewVSCode() async throws {
    try await renderAgentChat(.vsCode, filename: "VSCode.png", title: "VS Code",
                              bubbleColor: NSColor(rgb: 0xf0f3f6))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewXcode() async throws {
    try await renderAgentChat(.xcode, filename: "Xcode.png", title: "Xcode  /  Coding Assistant",
                              bubbleColor: NSColor(rgb: 0xf2f2f7))
}

/// Render production overlays on the same synthetic exchange for each app.
/// No host windows, selections or real conversations are captured.
@MainActor private func renderAgentChat(_ app: ChatApp, filename: String, title: String = "",
                                       background: NSColor = .white,
                                       bubbleColor: NSColor = NSColor(white: 0.97, alpha: 1)) async throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let output = URL(fileURLWithPath: path, isDirectory: true).appending(path: filename)
    let width: CGFloat = switch app {
    case .devin, .cursor: 736
    case .vsCode: 786
    case .xcode: 1106
    case .kiro: 620
    default: 930
    }
    let size = CGSize(width: width, height: app == .kiro ? 340 : 310)
    let canvas = CGRect(origin: .zero, size: size)
    let viewport = canvas.divided(atDistance: [ChatApp.cursor, .vsCode, .kiro, .xcode].contains(app) ? 72 : 56, from: .minYEdge).remainder
    let column = switch app {
    case .xcode: viewport.insetBy(dx: (viewport.width - 695) / 2, dy: 0)
    case .kiro: viewport.insetBy(dx: 8, dy: 0)
    case .vsCode: VSCode.contentColumn(in: viewport)
    case .devin: Devin.contentColumn(in: viewport)
    case .cursor: Cursor.contentColumn(in: viewport)
    default: viewport.insetBy(dx: (viewport.width - 768) / 2, dy: 0)
    }
    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    let regular: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(white: 0.12, alpha: 1)
    ]
    let prompt = "How can I keep the chat from jumping when I load older messages?"
    let question = NSAttributedString(string: prompt, attributes: regular)
    let userBox = CGRect(x: app == .xcode ? column.minX + 9 : column.maxX - question.size().width - 15, y: 105,
                         width: question.size().width, height: 18)
    let lead = NSMutableAttributedString(string: "Use a stable scroll anchor to keep the first visible message in place.",
                                        attributes: regular)
    lead.addAttribute(.font, value: NSFont.systemFont(ofSize: 14, weight: .semibold),
                      range: (lead.string as NSString).range(of: "stable scroll anchor"))
    let leadBox = CGRect(x: app == .kiro ? column.minX : column.minX + 8, y: app == .kiro ? 196 : 166,
                         width: lead.size().width, height: 17)
    let steps = [
        "Save the ID of the first visible message and its distance from the top of the list.",
        "Insert the earlier messages without changing existing IDs.",
        "Restore the saved position after the next layout pass."
    ]
    let reply = ([lead.string] + steps).joined(separator: "\n")
    let messages = [ChatMessage(id: "prompt", role: .user, text: prompt),
                    ChatMessage(id: "reply", role: .assistant, text: reply)]
    var anchors = MessageAnchors(viewport: viewport, column: column).visible(in: messages) {
        $0.role == .user ? userBox : leadBox
    }
    let speaker = CGRect(x: 50, y: 151, width: 28, height: 20)
    if app == .kiro {
        anchors["prompt"] = Kiro.anchor(for: userBox, label: nil, in: viewport)
        anchors["reply"] = Kiro.anchor(for: leadBox, label: speaker, in: viewport)
    }
    func buttonFrame(_ id: String) throws -> CGRect {
        let anchor = try #require(anchors[id])
        return try #require(MessageButton.frame(for: anchor, in: viewport, allowNarrow: app.allowsNarrowButtons))
    }
    let play = try buttonFrame("prompt"), pause = try buttonFrame("reply")
    if app == .kiro {
        #expect(pause.minX > speaker.maxX && pause.maxY < leadBox.minY && play.maxX < userBox.minX)
    } else {
        #expect(play.midX == pause.midX && pause.maxX <= column.minX)
    }
    let strip = try #require(TransportLayout.frame(in: viewport, app: app))
    #expect(strip.midX == column.midX)

    let suite = "LocalTTS.preview.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = ProcessInfo.processInfo.environment["KOKORO_BUNDLE"].map { URL(fileURLWithPath: $0) }
    let model = AppModel(defaults: defaults, volume: 0, directory: folder ?? Voice.directory)
    defer { model.stop() }
    let target = "messages"
    model.player.load(Reading([ReaderCore.Passage(id: "reply", text: reply)], policy: .skip))
    model.player.seek(to: (reply as NSString).range(of: target).location)
    let host = NSHostingView(rootView: Transport(model: model).frame(width: strip.width, height: strip.height))
    let panel = NSPanel(contentRect: host.bounds, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    defer { panel.orderOut(nil) }
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.appearance = NSAppearance(named: .aqua)
    panel.contentView = host
    panel.setContentSize(strip.size)
    let deadline = ContinuousClock.now + .seconds(15)
    while model.player.state == .preparing && .now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
    try #require(model.player.state == .speaking)
    host.layoutSubtreeIfNeeded()
    let controls = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: controls)

    let rows = steps.enumerated().map { index, text in
        let line = NSAttributedString(string: text, attributes: regular)
        let rect = CGRect(x: leadBox.minX + 20, y: leadBox.minY + 38 + CGFloat(index) * 24, width: line.size().width, height: 17)
        return (line, appKit(rect))
    }
    let (active, box) = rows[1]
    let glyphs = CTLineCreateWithAttributedString(active)
    let full = NSRange(location: 0, length: active.length)
    let rendered = try #require(RenderedText(in: active.string, range: full, viewport: canvas) { range in
        let left = CTLineGetOffsetForStringIndex(glyphs, range.location, nil)
        let right = CTLineGetOffsetForStringIndex(glyphs, NSMaxRange(range), nil)
        return CGRect(x: box.minX + left, y: box.minY, width: right - left, height: box.height)
    })
    let marker = HighlightView(frame: canvas)
    marker.style = model.highlight
    marker.sentences = rendered.rectangles
    marker.words = rendered.rectangles(for: (active.string as NSString).range(of: target))
    try #require(marker.words.count == 1 && marker.sentences.count == 1)
    #expect(marker.sentences[0].contains(marker.words[0]))
    let tint = NSImage(size: size)
    tint.lockFocus()
    marker.draw(canvas)
    tint.unlockFocus()

    let image = NSImage(size: size)
    image.lockFocus()
    background.setFill()
    canvas.fill()
    (title as NSString).draw(at: CGPoint(x: 24, y: size.height - 37), withAttributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor(rgb: 0x393834)
    ])
    NSColor(white: 0.91, alpha: 1).setFill()
    CGRect(x: 0, y: size.height - viewport.minY, width: size.width, height: 0.5).fill()
    let player = NSImage(size: strip.size)
    player.addRepresentation(controls)
    player.draw(in: appKit(strip))
    let bubble = NSBezierPath(roundedRect: appKit(userBox).insetBy(dx: -15, dy: -12), xRadius: 12, yRadius: 12)
    bubbleColor.setFill()
    bubble.fill()
    NSColor(white: 0.9, alpha: 1).setStroke()
    bubble.stroke()
    question.draw(at: appKit(userBox).origin)
    if app == .kiro {
        NSColor(rgb: 0x7355dc).setFill()
        NSBezierPath(ovalIn: appKit(CGRect(x: 14, y: 149, width: 24, height: 24))).fill()
        ("Kiro" as NSString).draw(at: appKit(speaker).origin, withAttributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor(rgb: 0x26202e)
        ])
    }
    lead.draw(at: appKit(leadBox).origin)
    for (index, row) in rows.enumerated() {
        ("\(index + 1)." as NSString).draw(at: CGPoint(x: leadBox.minX, y: row.1.minY), withAttributes: regular)
        row.0.draw(at: row.1.origin)
    }
    for (frame, active) in [(play, false), (pause, true)] {
        let button = MessageButton(frame: CGRect(origin: .zero, size: frame.size))
        button.update(active: active, playing: active)
        let icon = NSImage(size: frame.size)
        icon.lockFocus()
        button.draw(button.bounds)
        icon.unlockFocus()
        icon.draw(in: appKit(frame))
    }
    tint.draw(in: canvas)
    image.unlockFocus()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: output)
}

@Test(arguments: [336, 500])
@MainActor func devinShowsPlayInsideFullWidthHistory(width: Int) throws {
    let viewport = CGRect(x: 540, y: -900, width: CGFloat(width), height: 600)
    let column = Devin.contentColumn(in: viewport)
    let anchors = MessageAnchors(viewport: viewport, column: column)
    let line = CGRect(x: column.minX, y: -850, width: 185, height: 17)
    let anchor = try #require(anchors.anchor(for: line))
    let button = try #require(MessageButton.frame(for: anchor, in: viewport, allowNarrow: ChatApp.devin.allowsNarrowButtons))
    #expect(viewport.contains(button))
    #expect(button.maxX < line.minX)
}

@Test @MainActor func t3CodePreservesMinimapHitTargets() throws {
    let viewport = CGRect(x: 463, y: 89, width: 843, height: 728)
    let reply = CGRect(x: 517, y: 403, width: 736, height: 74)
    let rail = CGRect(x: 495, y: 279, width: 21, height: 296)
    let navigation = CGRect(x: 489, y: 253, width: 20, height: 20)
    let column = T3Code.contentColumn(in: reply, avoiding: [rail, navigation])
    let anchors = MessageAnchors(viewport: viewport, column: column)
    for y: CGFloat in [253, 409] {
        let anchor = try #require(anchors.anchor(for: CGRect(x: 521, y: y, width: 192, height: 18)))
        let button = try #require(MessageButton.frame(for: anchor, in: viewport, allowNarrow: true))
        #expect(!button.intersects(rail) && !button.intersects(navigation))
        #expect(viewport.contains(button))
    }
}

@Test @MainActor func cursorControlsClearThePinnedPrompt() throws {
    let area = CGRect(x: 607, y: -810, width: 319, height: 577)
    let line = CGRect(x: 626, y: -802, width: 207, height: 17)
    let strip = try #require(TransportLayout.frame(in: area, app: .cursor))
    #expect(strip.maxY <= area.minY)
    let layout = MessageAnchors(viewport: area, column: Cursor.contentColumn(in: area))
    let anchor = try #require(layout.anchor(for: line))
    let play = try #require(MessageButton.frame(for: anchor, in: area, allowNarrow: ChatApp.cursor.allowsNarrowButtons))
    #expect(!strip.intersects(play) && play.maxX < line.minX)
}

@Test @MainActor func vsCodeSidebarKeepsThePlayerAboveTheHistory() throws {
    let area = CGRect(x: 1318, y: -890, width: 289, height: 654)
    let strip = try #require(TransportLayout.frame(in: area, app: .vsCode))
    #expect(strip.maxY <= area.minY && strip.minX >= area.minX && strip.maxX <= area.maxX)
    let line = CGRect(x: 1342, y: -686, width: 249, height: 16)
    let layout = MessageAnchors(viewport: area, column: VSCode.contentColumn(in: area))
    let anchor = try #require(layout.anchor(for: line))
    let play = try #require(MessageButton.frame(for: anchor, in: area, allowNarrow: ChatApp.vsCode.allowsNarrowButtons))
    #expect(area.contains(play) && play.maxX < line.minX)
}
