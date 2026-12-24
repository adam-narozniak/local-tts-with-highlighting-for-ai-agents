import AppKit
import CoreText
import ReaderCore
import SwiftUI
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

/// Render the production overlays on a synthetic Antigravity exchange. The
/// transcript is a centered 768-point column inside the scrollable pane.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewAntigravity() async throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let output = URL(fileURLWithPath: path, isDirectory: true).appending(path: "Antigravity.png")
    let size = CGSize(width: 930, height: 310)
    let canvas = CGRect(origin: .zero, size: size)
    let viewport = canvas.divided(atDistance: 56, from: .minYEdge).remainder
    let column = viewport.insetBy(dx: (viewport.width - 768) / 2, dy: 0)
    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    let regular: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(white: 0.12, alpha: 1)
    ]
    let prompt = "How can I keep the chat from jumping when I load older messages?"
    let question = NSAttributedString(string: prompt, attributes: regular)
    let userBox = CGRect(x: column.maxX - question.size().width - 15, y: 105,
                         width: question.size().width, height: 18)
    let lead = NSMutableAttributedString(string: "Use a stable scroll anchor to keep the first visible message in place.",
                                        attributes: regular)
    lead.addAttribute(.font, value: NSFont.systemFont(ofSize: 14, weight: .semibold),
                      range: (lead.string as NSString).range(of: "stable scroll anchor"))
    let leadBox = CGRect(x: column.minX + 8, y: 166, width: lead.size().width, height: 17)
    let steps = [
        "Save the ID of the first visible message and its distance from the top of the list.",
        "Insert the earlier messages without changing existing IDs.",
        "Restore the saved position after the next layout pass."
    ]
    let reply = ([lead.string] + steps).joined(separator: "\n")
    let messages = [ChatMessage(id: "prompt", role: .user, text: prompt),
                    ChatMessage(id: "reply", role: .assistant, text: reply)]
    let anchors = MessageAnchors(viewport: viewport, column: column).visible(in: messages) {
        $0.role == .user ? userBox : leadBox
    }
    let play = try #require(anchors["prompt"].flatMap { MessageButton.frame(for: $0, in: viewport) })
    let pause = try #require(anchors["reply"].flatMap { MessageButton.frame(for: $0, in: viewport) })
    #expect(play.midX == pause.midX && pause.maxX <= column.minX)
    let strip = try #require(TransportLayout.frame(in: viewport))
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
        let rect = CGRect(x: leadBox.minX + 20, y: 204 + CGFloat(index) * 24, width: line.size().width, height: 17)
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
    NSColor.white.setFill()
    canvas.fill()
    NSColor(white: 0.91, alpha: 1).setFill()
    CGRect(x: 0, y: size.height - viewport.minY, width: size.width, height: 0.5).fill()
    let player = NSImage(size: strip.size)
    player.addRepresentation(controls)
    player.draw(in: appKit(strip))
    let bubble = NSBezierPath(roundedRect: appKit(userBox).insetBy(dx: -15, dy: -12), xRadius: 12, yRadius: 12)
    NSColor(white: 0.97, alpha: 1).setFill()
    bubble.fill()
    NSColor(white: 0.9, alpha: 1).setStroke()
    bubble.stroke()
    question.draw(at: appKit(userBox).origin)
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
