import AppKit
import Testing
@testable import LocalTTS

/// The panel sits above ChatGPT's text. A translucent overlay whose pixels
/// are independent of the spoken string cannot move or replace its glyphs.
@Test(arguments: [17, 18])
@MainActor func defaultHighlightPreservesGlyphsWhenScrollingStops(lineHeight: Int) throws {
    let view = HighlightView(frame: CGRect(x: 0, y: 0, width: 144, height: 36))
    let word = "jumping"
    let width = (word as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14.1)]).width
    view.words = [CGRect(x: 48, y: 9, width: width, height: CGFloat(lineHeight))]
    view.sentences = [CGRect(x: 8, y: 9, width: 128, height: CGFloat(lineHeight))]

    // Tracking used to omit the label, then repaint it when scrolling stopped.
    let scrolling = try pixels(of: view)
    view.text = word
    let resting = try pixels(of: view)
    let changedBytes = zip(scrolling, resting).count { $0 != $1 }
    #expect(changedBytes == 0)

    let opaquePixels = stride(from: 3, to: resting.count, by: 4).count { resting[$0] == 255 }
    #expect(opaquePixels == 0)

    // Sample the middle of the line, clear of rounded corners and outlines.
    func tint(_ rgba: Data, x: Int) -> Data {
        let start = 4 * (Int(view.bounds.midY * view.bounds.width) + x)
        return rgba.subdata(in: start..<(start + 4))
    }
    let sentence = tint(resting, x: 24)
    let spoken = tint(resting, x: 60)
    #expect(sentence[3] > 0)
    #expect(spoken[3] > 0)
    let contrast = (0..<3).map { abs(Int(spoken[$0]) - Int(sentence[$0])) }.max() ?? 0
    #expect(contrast > 20)

    // The word replaces the sentence tint so the two paints never stack.
    view.sentences = []
    let wordOnly = try tint(pixels(of: view), x: 60)
    #expect(wordOnly == spoken)
}

@MainActor private func pixels(of view: HighlightView) throws -> Data {
    let width = Int(view.bounds.width), height = Int(view.bounds.height)
    let bitmap = try #require(CGContext(data: nil, width: width, height: height,
                                        bitsPerComponent: 8, bytesPerRow: width * 4,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    view.draw(view.bounds)
    let data = try #require(bitmap.data)
    return Data(bytes: data, count: bitmap.bytesPerRow * height)
}
