import Foundation
import Testing
@testable import ChatGPTAccess

@Test func preferNativeBoundsOnSecondaryDisplay() {
    let frame = CGRect(x: 120, y: -1010, width: 100, height: 17)
    let native = CGRect(x: 145, y: -1010, width: 27, height: 17)
    let actual = WordGeometry.rectangles(in: "Hello world", range: NSRange(location: 0, length: 5),
                                         frame: frame, previous: nil, native: native)
    #expect(actual == [native])
}

@Test func fileCaptionHighlightLeavesRoomForTheIcon() throws {
    let caption = "Trail report"
    for scale: CGFloat in [1, 1.25] {
        let frame = CGRect(x: 120, y: 145, width: 91 * scale, height: 17 * scale)
        func box(_ target: String) throws -> CGRect {
            let range = (caption as NSString).range(of: target)
            let rects = WordGeometry.rectangles(in: caption, range: range, frame: frame,
                                                previous: nil, native: nil, leadingIcon: true)
            return try #require(rects.first)
        }
        let first = try box("Trail"), last = try box("report"), whole = try box(caption)
        #expect(first.minX == frame.minX + 18 * scale)
        #expect(first.maxX < last.minX)
        #expect(abs(last.maxX - frame.maxX) < 0.01)
        #expect(whole == first.union(last))
    }
}

@Test func projectAWordWithinAXTextFrame() throws {
    let frame = CGRect(x: 120, y: -100, width: 120, height: 17)
    let text = "Read these words."
    let rects = WordGeometry.rectangles(in: text, range: (text as NSString).range(of: "these"),
                                        frame: frame, previous: nil, native: .zero)
    let word = try #require(rects.first)
    #expect(frame.contains(word))
    #expect(word.minX > frame.minX && word.maxX < frame.maxX)
    #expect(word.width > 25)
    let clipped = CGRect(x: 120, y: -100, width: 120, height: 1)
    #expect(WordGeometry.rectangles(in: text, range: NSRange(location: 0, length: 4),
                                    frame: clipped, previous: nil, native: nil).isEmpty)
}

@Test func wrappedTextSeparatesLinesAndRejectsTruncation() throws {
    let text = "The words wrap onto a second line."
    let frame = CGRect(x: 0, y: 0, width: 145, height: 40)
    let range = NSRange(location: 0, length: text.utf16.count)
    let lines = WordGeometry.rectangles(in: text, range: range, frame: frame, previous: nil, native: nil)
    try #require(lines.count == 2)
    #expect(lines[1].minY == 23)
    #expect(lines.allSatisfy(frame.contains))
    #expect(WordGeometry.rectangles(in: text + String(repeating: " too long", count: 8),
                                    range: range, frame: frame, previous: nil, native: nil).isEmpty)
}

@Test func hitTestingUsesTheDisplayedBoundsAndSelectionLimits() throws {
    let frame = CGRect(x: 312, y: -937, width: 145, height: 40)
    let text = "The words wrap onto a second line."
    let word = (text as NSString).range(of: "second")
    let rects = WordGeometry.rectangles(in: text, range: word, frame: frame, previous: nil, native: nil)
    let rect = try #require(rects.first)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    let all = NSRange(location: 0, length: text.utf16.count)
    #expect(WordGeometry.hit(at: point, in: text, range: all,
                             frame: frame, previous: nil, native: nil)?.offset == word.location)
    let prefix = NSRange(location: 0, length: word.location)
    #expect(WordGeometry.hit(at: point, in: text, range: prefix,
                             frame: frame, previous: nil, native: nil) == nil)
    let gap = CGPoint(x: frame.minX, y: frame.minY + 19)
    #expect(WordGeometry.hit(at: gap, in: text, range: all, frame: frame, previous: nil, native: nil) == nil)
}

@Test func hoveringAWrappedWordReturnsOnlyTheFragmentUnderThePointer() throws {
    let text = String(repeating: "x", count: 16)
    let word = NSRange(location: 0, length: text.utf16.count)
    let frame = CGRect(x: 312, y: -937, width: 80, height: 40)
    let fragments = WordGeometry.rectangles(in: text, range: word, frame: frame, previous: nil, native: nil)
    try #require(fragments.count == 2)
    for rect in fragments {
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let hit = WordGeometry.hit(at: point, in: text, range: word, frame: frame,
                                   previous: nil, native: nil) { _ in
            Issue.record("A projected hit must reuse its line measurement.")
            return nil
        }
        #expect(hit?.offset == word.location)
        #expect(hit?.frame == rect)
        #expect(hit?.line == rect)
    }
}

@Test func hoverLinesBridgeOnlyInteriorSpacesWithoutMakingThemClickable() throws {
    let text = "   one two   \nthree   "
    let all = NSRange(location: 0, length: text.utf16.count)
    let frame = CGRect(x: 312, y: -937, width: 140, height: 35)
    func bounds(_ value: String) throws -> CGRect {
        let range = (text as NSString).range(of: value)
        return try #require(WordGeometry.rectangles(in: text, range: range, frame: frame,
                                                     previous: nil, native: nil, code: true).first)
    }
    let first = try bounds("one two")
    let second = try bounds("three")
    for (word, line) in [("one", first), ("two", first), ("three", second)] {
        let box = try bounds(word)
        let hit = WordGeometry.hit(at: CGPoint(x: box.midX, y: box.midY), in: text, range: all,
                                   frame: frame, previous: nil, native: nil, code: true)
        #expect(hit?.frame == box)
        #expect(hit?.line == line)
        #expect(line.maxX < frame.maxX)
    }
    let space = try CGPoint(x: (bounds("one").maxX + bounds("two").minX) / 2, y: first.midY)
    #expect(first.contains(space))
    for point in [space, CGPoint(x: frame.minX + 1, y: first.midY),
                  CGPoint(x: first.maxX + 1, y: first.midY), CGPoint(x: frame.maxX - 1, y: second.midY)] {
        #expect(WordGeometry.hit(at: point, in: text, range: all, frame: frame,
                                 previous: nil, native: nil, code: true) == nil)
    }
}

@Test func nativeHitKeepsItsOffsetEvenWhenWordBoundsAreUnavailable() throws {
    let text = "Read these words."
    let all = NSRange(location: 0, length: text.utf16.count)
    let span = (text as NSString).range(of: "these")
    let native = NSRange(location: span.location + 2, length: 1)
    let frame = CGRect(x: 312, y: -937, width: 100, height: 40)
    let rect = CGRect(x: 345, y: -937, width: 29, height: 17)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    for box in [rect, nil, .zero, frame, rect.offsetBy(dx: 30, dy: 0)] {
        let hit = WordGeometry.hit(at: point, in: text, range: all, frame: frame,
                                   previous: nil, native: native) { requested in
            #expect(requested == span)
            return box
        }
        #expect(hit?.offset == span.location)
        #expect(hit?.frame == (box == rect ? rect : nil))
        #expect(hit?.line == (box == rect ? rect : nil))
    }
    let space = NSRange(location: span.location - 1, length: 1)
    #expect(WordGeometry.hit(at: point, in: text, range: all, frame: frame, previous: nil, native: space) == nil)
}

@Test func projectedHitRespectsPartialWordSelectionsAndGaps() throws {
    let text = "Read these words."
    let frame = CGRect(x: 312, y: -937, width: 128, height: 17)
    let selection = (text as NSString).range(of: "ese wor")
    let word = (text as NSString).range(of: "ese")
    let rect = try #require(WordGeometry.rectangles(in: text, range: word, frame: frame,
                                                    previous: nil, native: nil).first)
    func hit(_ x: CGFloat) -> (offset: Int, frame: CGRect?, line: CGRect?)? {
        WordGeometry.hit(at: CGPoint(x: x, y: frame.midY), in: text, range: selection,
                         frame: frame, previous: nil, native: nil)
    }
    let selected = try #require(WordGeometry.rectangles(in: text, range: selection, frame: frame,
                                                        previous: nil, native: nil).first)
    #expect(hit(rect.midX)?.frame == rect)
    #expect(hit(rect.midX)?.line == selected)
    #expect(hit(selected.maxX - 2)?.line == selected)
    #expect(hit(selected.maxX + 2) == nil)
    #expect(hit(rect.minX - 2) == nil)
    #expect(hit(rect.maxX + 1) == nil)
}

@Test func codeBlockGridAndOffset() throws {
    let frame = CGRect(x: 333, y: -856, width: 80, height: 55)
    let text = "let a = 1\nprint(a)\nlet b = 2"
    let word = (text as NSString).range(of: "print(a)")
    let rects = WordGeometry.rectangles(in: text, range: word, frame: frame, previous: nil, native: nil, code: true)
    let rect = try #require(rects.first)
    #expect(rect.minY == frame.minY + 20)
    let hit = WordGeometry.hit(at: CGPoint(x: rect.midX, y: rect.midY), in: text, range: word,
                               frame: frame, previous: nil, native: nil, code: true)
    #expect(hit?.offset == word.location)
}

@Test func fullWidthCodeLineDoesNotPushLaterWordsDown() throws {
    let frame = CGRect(x: 333, y: -856, width: 232, height: 375)
    let rows = [String(repeating: "x", count: 32)] + Array(repeating: "next", count: 17) + ["last"]
    let text = rows.joined(separator: "\n")
    let range = (text as NSString).range(of: "last")
    let rects = WordGeometry.rectangles(in: text, range: range, frame: frame, previous: nil, native: nil, code: true)
    let last = try #require(rects.first)
    #expect(last.maxY == frame.maxY)
}

@Test func styledBulletWrapsBelowTheLabelAndTracksBothScrollDirections() throws {
    let text = "The words wrap onto a second line."
    let word = (text as NSString).range(of: "second")
    let range = NSRange(location: 0, length: text.utf16.count)
    for y: CGFloat in [-780, -806, -764, -780] {
        let label = CGRect(x: 729, y: y, width: 41, height: 18)
        // The wrapped run and label have the same AXFrame origin. The
        // first glyph of the run actually starts to the right of the label.
        let frame = CGRect(x: label.minX, y: y, width: 169, height: 41)
        let lines = WordGeometry.rectangles(in: text, range: range, frame: frame, previous: label, native: nil)
        try #require(lines.count == 2)
        #expect(lines[0].minX == label.maxX)
        #expect(lines[1].minX == label.minX)
        #expect(lines[1].minY == y + 23)
        let sentence = WordGeometry.sentenceLines([label] + lines)
        #expect(sentence == [label.union(lines[0]), lines[1]])
        let box = try #require(WordGeometry.rectangles(in: text, range: word, frame: frame,
                                                       previous: label, native: nil).first)
        #expect(lines[1].contains(box))
        let hit = WordGeometry.hit(at: CGPoint(x: box.midX, y: box.midY), in: text, range: range,
                                   frame: frame, previous: label, native: nil)
        #expect(hit?.offset == word.location)
        #expect(WordGeometry.hit(at: CGPoint(x: label.midX, y: label.midY), in: text,
                                 range: range, frame: frame, previous: label, native: nil) == nil)
    }
}

@Test func sentenceBandsPreserveSeparateCellsAndIndentedRows() {
    let first = CGRect(x: 729, y: -440, width: 110, height: 18)
    let second = first.offsetBy(dx: 120, dy: 0)
    let third = first.offsetBy(dx: 24, dy: 23)
    #expect(WordGeometry.sentenceLines([first, second, third]) == [first, second, third])
}
