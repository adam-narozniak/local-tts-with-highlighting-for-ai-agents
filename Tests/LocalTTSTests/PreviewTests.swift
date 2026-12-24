import AppKit
import CoreText
import ReaderCore
import SwiftUI
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

// Render the production overlay views against a synthetic, in-memory text run.
// The fixture is never shown on the desktop and never reads a real window.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func preview() async throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let defaults = UserDefaults(suiteName: "LocalTTS.preview")!
    let folder = ProcessInfo.processInfo.environment["KOKORO_BUNDLE"].map { URL(fileURLWithPath: $0) }
    let model = AppModel(defaults: defaults, volume: 0, directory: folder ?? Voice.directory)
    model.trusted = true
    let line = "Each word lights up in the original message as you listen."
    let passage = Reading([ReaderCore.Passage(id: "example", text: line)], policy: .read)
    model.player.load(passage)
    let target = (line as NSString).range(of: "original")
    model.player.seek(to: target.location)
    defer { model.stop() }
    let strip = NSHostingView(rootView: Transport(model: model)
        .frame(width: TransportLayout.width, height: TransportLayout.height))
    let small = NSHostingView(rootView: Transport(model: model).frame(width: 300, height: TransportLayout.height))
    let settings = SettingsView.Page.allCases.map { page in
        NSHostingView(rootView: SettingsView(model: model, page: page).background(Color(nsColor: .windowBackgroundColor)))
    }
    let play = MessageButton(frame: .zero)
    let pause = MessageButton(frame: .zero)
    play.update(active: false, playing: false)
    pause.update(active: true, playing: true)
    let views: [NSView] = [strip, small, play, pause] + settings
    let panels = views.map { view in
        let panel = NSPanel(contentRect: .init(origin: .zero, size: view.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .aqua)
        panel.contentView = view
        if view is MessageButton {
            panel.setContentSize(NSSize(width: MessageButton.targetSize, height: MessageButton.targetSize))
        }
        view.layoutSubtreeIfNeeded()
        return panel
    }
    defer { panels.forEach { $0.orderOut(nil) } }
    let deadline = ContinuousClock.now + .seconds(15)
    while model.player.state == .preparing && .now < deadline {
        try await Task.sleep(for: .milliseconds(100))
    }
    try await Task.sleep(for: .milliseconds(100))

    func snapshot(_ view: NSView) throws -> NSImage {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.frame.size)
        image.addRepresentation(rep)
        return image
    }

    func save(_ image: NSImage, _ name: String) throws {
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appending(path: name + ".png"))
    }

    for (view, page) in zip(settings, SettingsView.Page.allCases) {
        try save(snapshot(view), page.rawValue)
    }
    try save(snapshot(small), "Narrow")
    let controls = try snapshot(strip)
    let font = NSFont.systemFont(ofSize: 14.1)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let frame = CGRect(x: 0, y: 0, width: (line as NSString).size(withAttributes: attributes).width, height: 17)
    let marker = HighlightView(frame: frame)
    marker.sentences = [frame]
    marker.style = model.highlight
    marker.text = (line as NSString).substring(with: target)
    marker.words = WordGeometry.rectangles(in: line, range: target,
                                           frame: frame, previous: nil, native: nil)
    try #require(!marker.words.isEmpty)
    let image = NSImage(size: NSSize(width: 720, height: 224))
    let viewport = CGRect(x: 0, y: 56, width: image.size.width, height: image.size.height - 56)
    let position = try #require(TransportLayout.frame(in: viewport))
    let column = CGRect(x: 100, y: viewport.minY, width: 520, height: viewport.height)
    let question = "Can you read this reply aloud?" as NSString
    let width = question.size(withAttributes: attributes).width
    let userLine = CGRect(x: column.maxX - width - 16, y: 118, width: width, height: frame.height)
    let replyLine = CGRect(x: column.minX, y: 174, width: frame.width, height: frame.height)
    let messages = [ChatMessage(id: "user", role: .user, text: question as String),
                    ChatMessage(id: "assistant", role: .assistant, text: line)]
    let anchors = MessageAnchors(viewport: viewport, column: column).visible(in: messages) {
        $0.role == .user ? userLine : replyLine
    }
    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: image.size.height - rect.maxY, width: rect.width, height: rect.height)
    }
    func buttonFrame(_ id: String) throws -> CGRect {
        let anchor = try #require(anchors[id])
        let target = try #require(MessageButton.frame(for: anchor, in: viewport))
        return appKit(target)
    }
    let playBox = try buttonFrame("user"), pauseBox = try buttonFrame("assistant")
    #expect(playBox.midX == pauseBox.midX)
    let playImage = try snapshot(play), pauseImage = try snapshot(pause)
    image.lockFocus()
    NSColor.white.setFill()
    NSRect(origin: .zero, size: image.size).fill()
    controls.draw(in: appKit(position))
    NSColor(white: 0.91, alpha: 1).setFill()
    NSRect(x: 0, y: image.size.height - 89, width: image.size.width, height: 0.5).fill()
    NSColor(white: 0.95, alpha: 1).setFill()
    NSBezierPath(roundedRect: appKit(userLine).insetBy(dx: -16, dy: -11), xRadius: 19, yRadius: 19).fill()
    question.draw(at: appKit(userLine).origin, withAttributes: attributes)
    playImage.draw(in: playBox)
    pauseImage.draw(in: pauseBox)
    (line as NSString).draw(at: appKit(replyLine).origin, withAttributes: attributes)
    let overlay = NSImage(size: frame.size)
    overlay.lockFocus()
    marker.draw(frame)
    overlay.unlockFocus()
    overlay.draw(in: appKit(replyLine))
    image.unlockFocus()
    try save(image, "Inline")
}

/// Draw a sanitized list with AppKit text independently of the reader's
/// estimated rectangles. The two-line item mirrors Chromium's static runs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewBullets() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let url = URL(fileURLWithPath: path, isDirectory: true).appending(path: "Bullets.png")
    let regular: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14.1), .foregroundColor: NSColor.black
    ]
    let bold: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14.1, weight: .semibold), .foregroundColor: NSColor.black
    ]
    let label = "Coastal trail" as NSString
    let first = " follows the cliffs from the old lighthouse down to a"
    let last = "quiet beach just beyond the headland."
    let body = first + " " + last
    let target = (body as NSString).range(of: "beach")
    let prefix = CGRect(x: 55, y: 58, width: label.size(withAttributes: bold).width, height: 17)
    let frame = CGRect(x: prefix.minX, y: prefix.minY,
                       width: prefix.width + (first as NSString).size(withAttributes: regular).width, height: 40)
    let whole = NSRange(location: 0, length: body.utf16.count)
    let fragments = WordGeometry.rectangles(in: body, range: whole, frame: frame, previous: prefix, native: nil)
    try #require(fragments.count == 2)
    let word = try #require(WordGeometry.rectangles(in: body, range: target, frame: frame,
                                                    previous: prefix, native: nil).first)
    let expectedX = frame.minX + ("quiet " as NSString).size(withAttributes: regular).width
    #expect(abs(expectedX - word.minX) < 1)
    #expect(word.minY == prefix.minY + 23)

    let size = CGSize(width: 550, height: 157)
    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }
    let marker = HighlightView(frame: CGRect(origin: .zero, size: size))
    marker.words = [appKit(word)]
    marker.sentences = WordGeometry.sentenceLines([prefix] + fragments).map(appKit)
    marker.text = (body as NSString).substring(with: target)
    let overlay = NSImage(size: size)
    overlay.lockFocus()
    marker.draw(marker.bounds)
    overlay.unlockFocus()
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    marker.bounds.fill()
    for y: CGFloat in [24, 58, 115] {
        NSColor(white: 0.25, alpha: 1).setFill()
        NSBezierPath(ovalIn: appKit(CGRect(x: 36, y: y + 6, width: 5, height: 5))).fill()
    }
    ("Garden loop winds through the orchard and past the pond." as NSString)
        .draw(at: appKit(prefix.offsetBy(dx: 0, dy: -34)).origin, withAttributes: regular)
    label.draw(at: appKit(prefix).origin, withAttributes: bold)
    (first as NSString).draw(at: appKit(prefix.offsetBy(dx: prefix.width, dy: 0)).origin, withAttributes: regular)
    (last as NSString).draw(at: appKit(prefix.offsetBy(dx: 0, dy: 23)).origin, withAttributes: regular)
    ("Ridge walk climbs to a lookout above the harbor." as NSString)
        .draw(at: appKit(prefix.offsetBy(dx: 0, dy: 57)).origin, withAttributes: regular)
    overlay.draw(in: marker.bounds)
    image.unlockFocus()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
}

/// Render the standard pointing hand at its AppKit hotspot on sample text.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewSeekCursor() throws {
    _ = NSApplication.shared
    let directory = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "SeekCursor.png")
    let size = CGSize(width: 432, height: 105)
    let viewport = CGRect(origin: .zero, size: size)
    let font = NSFont.systemFont(ofSize: 14.1)
    let body: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let text = "Open Settings → Shortcuts → Jump to word." as NSString
    let link = text.range(of: "Settings → Shortcuts → Jump to word")
    let line = NSMutableAttributedString(string: text as String, attributes: body)
    line.addAttributes([.foregroundColor: NSColor(rgb: 0x1d4ed8), .underlineStyle: 1], range: link)
    let sentence = CGRect(origin: CGPoint(x: 24, y: 64), size: text.size(withAttributes: body))
    let source = text.range(of: "Shortcuts")
    let marker = HighlightView(frame: viewport)
    marker.sentences = [sentence]
    marker.words = WordGeometry.rectangles(in: text as String, range: source, frame: sentence, previous: nil, native: nil)
    let overlay = NSImage(size: size)
    overlay.lockFocus()
    marker.draw(viewport)
    overlay.unlockFocus()

    let next = "You can change the gesture whenever you like." as NSString
    let prefix = ("You can change the gest" as NSString).size(withAttributes: body)
    let pointer = CGPoint(x: sentence.minX + prefix.width, y: 36)
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    viewport.fill()
    line.draw(at: sentence.origin)
    overlay.draw(in: viewport)
    next.draw(at: CGPoint(x: sentence.minX, y: 28), withAttributes: body)
    let cursor = NSCursor.pointingHand
    cursor.image.draw(at: CGPoint(x: pointer.x - cursor.hotSpot.x,
                                  y: pointer.y + cursor.hotSpot.y - cursor.image.size.height),
                      from: .zero, operation: .sourceOver, fraction: 1)
    image.unlockFocus()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
}

/// The space before the bold phrase belongs to the preceding text node.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewInlineHighlight() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let url = URL(fileURLWithPath: path, isDirectory: true).appending(path: "InlineHighlight.png")
    let runs = ["After leaving ", "the old harbor", ", follow the trail east."]
    let line = NSMutableAttributedString(string: runs.joined(), attributes: [
        .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black
    ])
    line.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14),
                      range: (line.string as NSString).range(of: runs[1]))
    let glyphs = CTLineCreateWithAttributedString(line)
    let viewport = CGRect(x: 0, y: 0, width: ceil(line.size().width) + 48, height: 65)
    let marker = HighlightView(frame: viewport)
    var base = 0
    var fragments: [CGRect] = []
    for run in runs {
        func bounds(_ span: NSRange) -> CGRect {
            let start = CTLineGetOffsetForStringIndex(glyphs, base + span.location, nil)
            let end = CTLineGetOffsetForStringIndex(glyphs, base + NSMaxRange(span), nil)
            return CGRect(x: 24 + start, y: 24, width: end - start, height: 17)
        }
        let range = NSRange(location: 0, length: run.utf16.count)
        let rendered = try #require(RenderedText(in: run, range: range, viewport: viewport, bounds: bounds))
        fragments += rendered.rectangles
        let target = (run as NSString).range(of: "harbor")
        if target.location != NSNotFound {
            marker.words = try #require(RenderedText(in: run, range: target, viewport: viewport, bounds: bounds)).rectangles
        }
        base += range.length
    }
    marker.sentences = WordGeometry.sentenceLines(fragments)
    try #require(marker.sentences.count == 1 && marker.words.count == 1)
    #expect(marker.sentences[0].contains(marker.words[0]))

    let overlay = NSImage(size: viewport.size)
    overlay.lockFocus()
    marker.draw(viewport)
    overlay.unlockFocus()
    let image = NSImage(size: viewport.size)
    image.lockFocus()
    NSColor.white.setFill()
    viewport.fill()
    line.draw(at: CGPoint(x: 24, y: 24))
    overlay.draw(in: viewport)
    image.unlockFocus()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
}
