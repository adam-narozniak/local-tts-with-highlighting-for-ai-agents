import Foundation
import Testing
@testable import ChatGPTAccess

/// Simulate AXBoundsForRange by unioning the actual glyph boxes in a
/// requested substring. Text, line breaks and widths are independent of
/// the machine's font metrics.
private struct Glyphs {
    let text: String
    let frames: [CGRect]

    func bounds(_ range: NSRange) -> CGRect? {
        guard range.length > 0, NSMaxRange(range) <= frames.count else { return nil }
        return frames[range.location..<NSMaxRange(range)].reduce(CGRect.null) { $0.union($1) }
    }

    var all: NSRange { NSRange(location: 0, length: text.utf16.count) }
}

private let visible = CGRect(x: 400, y: -900, width: 1100, height: 730)

@Test func listLayoutUsesActualWrapsAndPreservesTheIndentBesideABoldLabel() throws {
    // The label ends at 1124. The body spans three lines and its AXFrame
    // starts at 734. Its first visible word starts at 1127.
    for y: CGFloat in [-820, -924, -800, -820] {
        let first = CGRect(x: 1127, y: y, width: 291, height: 17)
        let second = CGRect(x: 734, y: y + 22, width: 625, height: 18)
        let last = CGRect(x: 734, y: y + 45, width: 44, height: 18)
        let prefixSpace = CGRect(x: 1123, y: y, width: 4, height: 17)
        let run = Glyphs(text: " a b c", frames: [prefixSpace, first, .null, second, .null, last])
        let layout = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
        let rows = [prefixSpace.union(first), second, last].map { $0.intersection(visible) }.filter { !$0.isNull }
        #expect(layout.rectangles == rows)
        #expect(layout.hit(at: CGPoint(x: 990, y: y + 8)) == nil)
        for (index, rect) in [first, second, last].enumerated() {
            let word = NSRange(location: 2 * index + 1, length: 1)
            let measured = try #require(RenderedText(in: run.text, range: word, viewport: visible, bounds: run.bounds))
            let clipped = rect.intersection(visible)
            if clipped.isNull {
                #expect(measured.rectangles.isEmpty)
            } else {
                #expect(measured.rectangles == [clipped])
                let center = CGPoint(x: clipped.midX, y: clipped.midY)
                #expect(layout.hit(at: center)?.offset == word.location)
                #expect(layout.hit(at: center)?.frame == clipped)
            }
        }
    }
}

@Test func nativeHitKeepsSpacesOutOfClicksAndRespectsSelection() throws {
    let x: CGFloat = 600
    let a = CGRect(x: x, y: -756, width: 14, height: 19)
    let space = CGRect(x: x + 14, y: a.minY, width: 5, height: 19)
    let b = CGRect(x: x + 19, y: a.minY, width: 11, height: 19)
    let run = Glyphs(text: "🌊 b", frames: [a, a, space, b])
    let line = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
    #expect(line.hit(at: CGPoint(x: space.midX, y: a.midY)) == nil)
    let hit = try #require(line.hit(at: CGPoint(x: b.midX, y: b.midY)))
    #expect(hit.offset == 3)
    #expect(hit.line == a.union(b))
    let selected = try #require(RenderedText(in: run.text, range: NSRange(location: 3, length: 1),
                                             viewport: visible, bounds: run.bounds))
    #expect(selected.rectangles == [b])
    #expect(selected.hit(at: CGPoint(x: a.midX, y: a.midY)) == nil)
}

@Test func aWrappedTokenHasOneSeekOffsetAndNoPhantomBoxBetweenLines() throws {
    let start = CGRect(x: 830, y: -550, width: 21, height: 25)
    let end = CGRect(x: 440, y: -516, width: 28, height: 24)
    let run = Glyphs(text: "A🌊bc", frames: [start, start, start, end, end])
    let layout = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
    #expect(layout.rectangles == [start, end])
    #expect(layout.hit(at: CGPoint(x: 655, y: start.midY)) == nil)
    #expect(layout.hit(at: CGPoint(x: end.midX, y: end.midY))?.offset == 0)
    #expect(layout.hit(at: CGPoint(x: end.midX, y: end.midY))?.frame == end)
}

@Test func wrappedLinkFrameLeavesTheNeighboringProseSeekable() throws {
    let first = CGRect(x: 1344, y: -446, width: 65, height: 18)
    let second = CGRect(x: 674, y: -424, width: 57, height: 18)
    let link = Glyphs(text: "A B", frames: [first, .null, second])
    for (box, x) in [(first, 686.0), (second, 737.0)] {
        let point = CGPoint(x: x, y: box.midY)
        let singleRow = CGRect(x: visible.minX, y: box.minY, width: visible.width, height: box.height)
        for viewport in [visible, singleRow] {
            let layout = try #require(RenderedText(in: link.text, range: link.all, viewport: viewport, bounds: link.bounds))
            #expect(first.union(second).contains(point))
            #expect(layout.inWrappedGap(at: point))
            #expect(!layout.inWrappedGap(at: CGPoint(x: box.midX, y: box.midY)))
        }
    }
}

@Test func offscreenNativeMeasurementsAreDistinctFromMissingBounds() throws {
    let run = Glyphs(text: "hi", frames: Array(repeating: CGRect(x: 750, y: -1400, width: 9, height: 16), count: 2))
    let offscreen = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
    #expect(offscreen.rectangles.isEmpty)
    #expect(RenderedText(in: run.text, range: run.all, viewport: visible) { _ in .zero } == nil)
    #expect(RenderedText(in: run.text, range: run.all, viewport: visible) { _ in nil } == nil)
}

@Test func sentenceIncludesTheSpaceOnEitherSideOfAFormatChange() throws {
    let a = CGRect(x: 701, y: -541, width: 99, height: 18)
    let space = CGRect(x: a.maxX, y: a.minY, width: 4, height: 18)
    let b = CGRect(x: space.maxX - 1, y: a.minY, width: 149, height: 18)
    let left = Glyphs(text: "A", frames: [a])
    let right = Glyphs(text: "B", frames: [b])
    let gap = CGPoint(x: space.midX, y: space.midY)
    for runs in [
        [Glyphs(text: "A ", frames: [a, space]), right],
        [left, Glyphs(text: " B", frames: [space, b])],
        [left, Glyphs(text: " ", frames: [space]), right]
    ] {
        let fragments = try runs.flatMap { run in
            let layout = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
            #expect(layout.hit(at: gap) == nil)
            return layout.rectangles
        }
        #expect(WordGeometry.sentenceLines(fragments) == [a.union(b)])
    }
    // A real gap, including one between table cells, must remain a gap.
    #expect(WordGeometry.sentenceLines([a, b]) == [a, b])
}

@Test func trailingSpaceExtendsOnlyItsOwnVisibleLineAndSelectedRange() throws {
    let first = CGRect(x: 790, y: -510, width: 40, height: 17)
    let last = CGRect(x: 710, y: -487, width: 60, height: 18)
    let space = CGRect(x: last.maxX, y: last.minY, width: 6, height: 18)
    let run = Glyphs(text: "A B\u{00a0}", frames: [first, .null, last, space])
    let full = try #require(RenderedText(in: run.text, range: run.all, viewport: visible, bounds: run.bounds))
    #expect(full.rectangles == [first, last.union(space)])
    let selected = try #require(RenderedText(in: run.text, range: NSRange(location: 0, length: 3),
                                             viewport: visible, bounds: run.bounds))
    #expect(selected.rectangles == [first, last])
    let acrossWrap = Glyphs(text: "A ", frames: [first, space])
    let clipped = try #require(RenderedText(in: acrossWrap.text, range: acrossWrap.all,
                                            viewport: visible, bounds: acrossWrap.bounds))
    #expect(clipped.rectangles == [first])
}
