import AppKit
import CoreText
import ReaderCore
import SwiftUI
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

private struct PreviewPane {
    let viewport: CGRect
    let gutter: CGFloat
    let prompt: String
    let lines: [String]
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewSideChat() async throws {
    let main = PreviewPane(viewport: CGRect(x: 0, y: 46, width: 336, height: 208), gutter: 16,
                           prompt: "Any short walks by the water?", lines: [
        "Start at the old lighthouse. Follow the",
        "boardwalk past the boat sheds, then turn",
        "left at the footbridge to reach the pier."
    ])
    let side = PreviewPane(viewport: CGRect(x: 336, y: 46, width: 867, height: 208), gutter: 65,
                           prompt: "Where should I stop for a photo before sunset?", lines: [
        "Try the bend just beyond the footbridge for a clear view of the harbor.",
        "The evening light catches the sails as the boats come in.",
        "Face the harbor to keep the sun behind you and frame the shot with the wooden posts."
    ])
    try await renderSideChat(.chatGPT, main: main, side: side, target: "evening")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewAntigravitySideChat() async throws {
    // The side chat has an extra 40-point title row under its tab strip.
    // The two AX frames share a point at the divider due to rounding.
    let main = PreviewPane(viewport: CGRect(x: 0, y: 40, width: 616, height: 248), gutter: 16,
                           prompt: "Why do old results sometimes appear while I type?", lines: [
        "A slow search can finish after a newer one and overwrite the results.",
        "Give each search a number. When a response arrives, compare its number",
        "with the latest one. Ignore the response if the numbers differ."
    ])
    let side = PreviewPane(viewport: CGRect(x: 615, y: 80, width: 632, height: 208), gutter: 16,
                           prompt: "How can I reproduce that in a test?", lines: [
        "Start two searches and hold the first response.",
        "Return the second result before you release the first one.",
        "Check that the newer result stays on screen."
    ])
    try await renderSideChat(.antigravity, main: main, side: side, target: "second")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewHermesSideChat() async throws {
    let main = PreviewPane(viewport: CGRect(x: 0, y: 46, width: 580, height: 214), gutter: 24,
                           prompt: "What happens in a split view?", lines: [
        "Each visible Hermes pane tracks its own transcript and scroll position.",
        "Start playback in either pane without moving keyboard focus.",
        "Highlights and buttons stay inside the pane you chose."
    ])
    let side = PreviewPane(viewport: CGRect(x: 579, y: 46, width: 600, height: 214), gutter: 24,
                           prompt: "Does closing one pane affect the other?", lines: [
        "Closing the reading pane stops playback immediately.",
        "Closing the other pane leaves the active reading untouched.",
        "Hidden tabs stay out of discovery until they become visible."
    ])
    try await renderSideChat(.hermes, main: main, side: side, target: "untouched.")
}

/// Two synthetic conversations. Only the side reply is playing. No real
/// window, selection or chat text is captured.
@MainActor private func renderSideChat(_ app: ChatApp, main: PreviewPane, side: PreviewPane,
                                       target: String) async throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let filename: String
    switch app {
    case .antigravity: filename = "AntigravitySideChat.png"
    case .hermes, .hermesDesktop: filename = "HermesSideChat.png"
    default: filename = "SideChat.png"
    }
    let output = URL(fileURLWithPath: path, isDirectory: true).appending(path: filename)
    let size = CGSize(width: side.viewport.maxX, height: side.viewport.maxY)
    let canvas = CGRect(origin: .zero, size: size)
    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    let reply = side.lines.joined(separator: "\n")
    let suite = "LocalTTS.preview.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = ProcessInfo.processInfo.environment["KOKORO_BUNDLE"].map { URL(fileURLWithPath: $0) }
    let model = AppModel(defaults: defaults, volume: 0, directory: folder ?? Voice.directory)
    defer { model.stop() }
    model.player.load(Reading([ReaderCore.Passage(id: "side-reply", text: reply)], policy: .skip))
    model.player.seek(to: (reply as NSString).range(of: target).location)

    let strip = try #require(TransportLayout.frame(in: side.viewport))
    #expect(abs(strip.midX - side.viewport.midX) <= 0.5 && !strip.intersects(main.viewport))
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
    let player = NSImage(size: strip.size)
    player.addRepresentation(controls)

    let regular: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14.1), .foregroundColor: NSColor(white: 0.1, alpha: 1)
    ]
    let marker = HighlightView(frame: canvas)
    marker.style = model.highlight
    let image = NSImage(size: size)
    func drawChat(_ pane: PreviewPane, active: Bool) throws {
        let viewport = pane.viewport
        let column = viewport.insetBy(dx: pane.gutter, dy: 0)
        let question = NSAttributedString(string: pane.prompt, attributes: regular)
        let user = CGRect(x: floor(column.maxX - question.size().width - 16), y: viewport.minY + 54,
                          width: question.size().width, height: 17)
        let bubble = user.insetBy(dx: -16, dy: -11)
        #expect(column.contains(bubble))
        let radius: CGFloat = app == .antigravity ? 12 : 19
        let path = NSBezierPath(roundedRect: appKit(bubble), xRadius: radius, yRadius: radius)
        NSColor(white: app == .antigravity ? 0.97 : 0.95, alpha: 1).setFill()
        path.fill()
        if app == .antigravity {
            NSColor(white: 0.9, alpha: 1).setStroke()
            path.stroke()
        }
        question.draw(at: appKit(user).origin)

        let first = CGRect(x: column.minX, y: user.minY + 57, width: column.width, height: 17)
            .insetBy(dx: app == .antigravity ? 8 : 0, dy: 0)
        let messages = [ChatMessage(id: "prompt", role: .user, text: pane.prompt),
                        ChatMessage(id: "reply", role: .assistant, text: pane.lines.joined(separator: "\n"))]
        let anchors = MessageAnchors(viewport: viewport, column: column).visible(in: messages) {
            $0.role == .user ? user : first
        }
        for message in messages {
            let anchor = try #require(anchors[message.id])
            let frame = try #require(MessageButton.frame(for: anchor, in: viewport,
                                                          allowNarrow: app.allowsNarrowButtons))
            #expect(viewport.contains(frame) && frame.maxX <= column.minX)
            if pane.gutter == 16 { #expect(frame.size == CGSize(width: 15, height: 30)) }
            let button = MessageButton(frame: CGRect(origin: .zero, size: frame.size))
            button.update(active: active && message.role == .assistant, playing: model.player.playing)
            let icon = NSImage(size: frame.size)
            icon.lockFocus()
            button.draw(button.bounds)
            icon.unlockFocus()
            icon.draw(in: appKit(frame))
        }
        for (index, text) in pane.lines.enumerated() {
            let line = NSAttributedString(string: text, attributes: regular)
            let box = first.offsetBy(dx: 0, dy: 24 * CGFloat(index))
            #expect(line.size().width <= box.width)
            line.draw(at: appKit(box).origin)
            guard active, text.contains(target) else { continue }
            let glyphs = CTLineCreateWithAttributedString(line)
            let full = NSRange(location: 0, length: line.length)
            let rendered = try #require(RenderedText(in: text, range: full, viewport: viewport) { range in
                let start = CTLineGetOffsetForStringIndex(glyphs, range.location, nil)
                let end = CTLineGetOffsetForStringIndex(glyphs, NSMaxRange(range), nil)
                return CGRect(x: box.minX + start, y: box.minY, width: end - start, height: box.height)
            })
            marker.sentences = rendered.rectangles.map(appKit)
            marker.words = rendered.rectangles(for: (text as NSString).range(of: target)).map(appKit)
        }
    }

    func drawPreview() throws {
        image.lockFocus()
        defer { image.unlockFocus() }
        NSColor.white.setFill()
        canvas.fill()
        NSColor(white: 0.88, alpha: 1).setFill()
        CGRect(x: side.viewport.minX - 0.5, y: 0, width: 0.5, height: size.height).fill()
        let headerHeight = main.viewport.minY
        CGRect(x: 0, y: size.height - headerHeight, width: size.width, height: 0.5).fill()
        if side.viewport.minY > headerHeight {
            CGRect(x: side.viewport.minX, y: size.height - side.viewport.minY,
                   width: side.viewport.width, height: 0.5).fill()
        }
        let title: String
        switch app {
        case .antigravity: title = "Antigravity"
        case .hermes, .hermesDesktop: title = "Hermes Agent"
        default: title = "ChatGPT"
        }
        for (label, x) in [(title, main.viewport.minX), ("Side chat", side.viewport.minX)] {
            (label as NSString).draw(at: CGPoint(x: x + 16, y: size.height - headerHeight / 2 - 9), withAttributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.black
            ])
        }
        player.draw(in: appKit(strip))
        try drawChat(main, active: false)
        try drawChat(side, active: true)
        try #require(marker.words.count == 1 && marker.sentences.count == 1)
        #expect(marker.sentences[0].contains(marker.words[0]))
        #expect(appKit(side.viewport).contains(marker.sentences[0]))
        let tint = NSImage(size: size)
        tint.lockFocus()
        marker.draw(canvas)
        tint.unlockFocus()
        tint.draw(in: canvas)
    }
    try drawPreview()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: output)
}
