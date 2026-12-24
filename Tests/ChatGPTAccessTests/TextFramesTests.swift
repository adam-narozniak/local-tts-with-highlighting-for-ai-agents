import Foundation
import Testing
@testable import ChatGPTAccess

private let area = CGRect(x: 200, y: -1050, width: 900, height: 900)
private let full = CGRect(x: 350, y: -560, width: 145, height: 40)
private let wrapped = "The words wrap onto a second line."

@Test func scrollingWrappedTextKeepsTheOriginalBaseline() throws {
    var cache = TextFrames()
    let short = CGRect(x: full.minX, y: area.minY, width: full.width, height: 17)
    #expect(cache.resolve(id: "a", text: wrapped, frame: short, scrollArea: area)?.frame == nil)
    #expect(cache.resolve(id: "a", text: wrapped, frame: full, scrollArea: area)?.frame == full)
    let restored = cache.resolve(id: "a", text: wrapped, frame: short, scrollArea: area)?.frame
    let top = try #require(restored)
    #expect(top.minY == short.minY - 23)
    let second = (wrapped as NSString).range(of: "second")
    let rects = WordGeometry.rectangles(in: wrapped, range: second, frame: top, previous: nil, native: nil)
    #expect(rects.first?.minY == area.minY)
    let bottom = CGRect(x: full.minX, y: area.maxY - 17, width: full.width, height: 17)
    #expect(cache.resolve(id: "a", text: wrapped, frame: bottom, scrollArea: area)?.frame.maxY == area.maxY + 23)
    #expect(cache.resolve(id: "a", text: wrapped, frame: full, scrollArea: area)?.frame == full)
}

@Test func clippedTextRequiresMatchingSourceAndLayout() {
    var cache = TextFrames()
    _ = cache.resolve(id: "a", text: wrapped, frame: full, scrollArea: area)?.frame
    var clipped = CGRect(x: full.minX, y: area.minY, width: full.width, height: 17)
    #expect(cache.resolve(id: "b", text: wrapped, frame: clipped, scrollArea: area)?.frame == nil)
    #expect(cache.resolve(id: "a", text: wrapped + "!", frame: clipped, scrollArea: area)?.frame == nil)
    clipped.size.width += 10
    #expect(cache.resolve(id: "a", text: wrapped, frame: clipped, scrollArea: area)?.frame == nil)
    clipped.size.width = full.width
    clipped.size.height = 1
    #expect(cache.resolve(id: "a", text: wrapped, frame: clipped, scrollArea: area)?.frame == nil)
    clipped.size.height = area.height
    #expect(cache.resolve(id: "a", text: wrapped, frame: clipped, scrollArea: area)?.frame == nil)
    cache.retain(["b"])
    clipped.size.height = 17
    #expect(cache.resolve(id: "a", text: wrapped, frame: clipped, scrollArea: area)?.frame == nil)
}

@Test func wrappingPreservesTheInsetOfAClippedInlinePrefix() throws {
    var cache = TextFrames()
    let prefix = CGRect(x: full.minX, y: full.minY, width: 40, height: 17)
    _ = cache.resolve(id: "a", text: wrapped, frame: full, previous: prefix, scrollArea: area)
    let short = CGRect(x: full.minX, y: area.minY, width: full.width, height: 17)
    let restored = cache.resolve(id: "a", text: wrapped, frame: short, scrollArea: area)
    let run = try #require(restored)
    #expect(run.previous?.minY == run.frame.minY)
    #expect(run.previous?.maxX == run.frame.minX + 40)
}
