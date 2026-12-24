import AppKit
import CoreText
import Testing
@testable import ChatGPTAccess
@testable import LocalTTS

/// A numbered item exposes its bold label and wrapped text as separate runs.
/// Core Text supplies the same glyph positions for drawing and range queries.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewOrderedList() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let url = URL(fileURLWithPath: path, isDirectory: true).appending(path: "OrderedList.png")
    let size = CGSize(width: 500, height: 178)
    let viewport = CGRect(origin: .zero, size: size)
    let font = NSFont.systemFont(ofSize: 14)
    let regular: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let bold: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.black
    ]
    let label = "Follow the boardwalk through the salt marsh"
    let body = " until you reach the footbridge, where herons often gather in the shallow water just before sunset."
    let item = NSMutableAttributedString(string: label, attributes: bold)
    item.append(NSAttributedString(string: body, attributes: regular))
    let setter = CTTypesetterCreateWithAttributedString(item)
    var lines: [CTLine] = []
    var start = 0
    while start < item.length {
        let count = CTTypesetterSuggestLineBreak(setter, start, 420)
        try #require(count > 0)
        lines.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: count)))
        start += count
    }
    try #require(lines.count == 3)
    let left: CGFloat = 53
    let top: CGFloat = 58
    let step: CGFloat = 23

    // A native multi-line range returns one enclosing box. In particular
    // the body's box starts under the number's indent, behind the bold label.
    func measure(_ text: String, from base: Int, range: NSRange) throws -> RenderedText {
        try #require(RenderedText(in: text, range: range, viewport: viewport) { local in
            let request = NSRange(location: base + local.location, length: local.length)
            var rect = CGRect.null
            for (index, line) in lines.enumerated() {
                let span = CTLineGetStringRange(line)
                let hit = NSIntersectionRange(request, NSRange(location: span.location, length: span.length))
                guard hit.length > 0 else { continue }
                let x = CTLineGetOffsetForStringIndex(line, hit.location, nil)
                let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(hit), nil)
                rect = rect.union(CGRect(x: left + x, y: top + step * CGFloat(index), width: end - x, height: 17))
            }
            return rect.isNull ? nil : rect
        })
    }

    let prefix = try measure(label, from: 0, range: NSRange(location: 0, length: label.utf16.count))
    let rest = try measure(body, from: label.utf16.count, range: NSRange(location: 0, length: body.utf16.count))
    let labelBox = try #require(prefix.rectangles.first)
    let bands = WordGeometry.sentenceLines(prefix.rectangles + rest.rectangles)
    let target = (body as NSString).range(of: "herons")
    let spoken = try measure(body, from: label.utf16.count, range: target)
    let word = try #require(spoken.rectangles.first)
    try #require(bands.count == 3)
    #expect(bands.allSatisfy { $0.minX == left })
    #expect(bands[0].width > labelBox.width)
    #expect(bands[2].width < bands[1].width)
    #expect(bands[1].contains(word))
    #expect(rest.hit(at: CGPoint(x: word.midX, y: word.midY))?.offset == target.location)

    func appKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }
    let marker = HighlightView(frame: viewport)
    marker.sentences = bands.map(appKit)
    marker.words = spoken.rectangles.map(appKit)
    let overlay = NSImage(size: size)
    overlay.lockFocus()
    marker.draw(viewport)
    overlay.unlockFocus()

    let image = NSImage(size: size)
    image.lockFocus()
    NSColor.white.setFill()
    viewport.fill()
    let context = NSGraphicsContext.current!.cgContext
    func draw(_ line: CTLine, x: CGFloat, y: CGFloat) {
        context.textPosition = CGPoint(x: x, y: size.height - y - font.ascender)
        CTLineDraw(line, context)
    }
    for (number, y) in [24.0, top, 138.0].enumerated() {
        let numberLabel = NSAttributedString(string: "\(number + 1).", attributes: regular)
        draw(CTLineCreateWithAttributedString(numberLabel), x: 28, y: y)
    }
    let first = NSAttributedString(string: "Start at the north gate and follow the blue trail markers.", attributes: regular)
    let last = NSAttributedString(string: "Turn left at the old boathouse to return to the station.", attributes: regular)
    draw(CTLineCreateWithAttributedString(first), x: left, y: 24)
    for (index, line) in lines.enumerated() {
        draw(line, x: left, y: top + step * CGFloat(index))
    }
    draw(CTLineCreateWithAttributedString(last), x: left, y: 138)
    overlay.draw(in: viewport)
    image.unlockFocus()
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    try bitmap.representation(using: .png, properties: [:])?.write(to: url)
}
