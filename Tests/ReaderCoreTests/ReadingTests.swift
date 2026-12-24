import Foundation
import Testing
@testable import ReaderCore

@Test func codeAndConversation() {
    let text = "  🎧 One.\nlet a = 1\nTwo!"
    let code = (text as NSString).range(of: "let a = 1")
    let input = [Passage(id: "a", text: text, code: [code]), Passage(id: "b", text: "Three.")]
    let stopped = Reading(input, policy: .stop)
    #expect(stopped.text == "🎧 One.")
    #expect(stopped.stoppedAtCode)
    let reading = Reading(input, policy: .skip)
    #expect(reading.text == "🎧 One.\n\nTwo!\n\nThree.")
    let second = reading.source(for: reading.words[2])
    #expect(second?.id == "a")
    #expect(second?.range == (text as NSString).range(of: "Two!"))
    #expect(reading.source(for: reading.words[3])?.id == "b")
    #expect(Reading(input, policy: .read).text.contains("let a = 1"))
}

@Test func chunkingAndJumps() throws {
    let reading = Reading([Passage(id: "a", text: "Hello there. Next sentence! Another line.")], policy: .read)
    #expect(reading.nextChunk(from: 0) == NSRange(location: 0, length: 12))
    #expect(reading.nextChunk(from: 0, limit: 6) == NSRange(location: 0, length: 5))
    #expect(reading.jump(from: 4, by: 1) == 13)
    #expect(reading.jump(from: 14, by: -1) == 0)
    #expect(reading.nextChunk(from: 12)?.location == 13)
    #expect(reading.nextChunk(from: 41) == nil)
    #expect(reading.word(at: 6)?.length == 6)
}

@Test func neverSplitGraphemesOrRepeatLongTokens() throws {
    let text = "a" + String(repeating: "👩‍💻", count: 100) + "b"
    let reading = Reading([Passage(id: "a", text: text)], policy: .read)
    var output = "", offset = 0
    while let chunk = reading.nextChunk(from: offset, limit: 12) {
        #expect(chunk.length > 0 && chunk.length <= 12)
        output += text[try #require(Range(chunk, in: text))]
        offset = NSMaxRange(chunk)
    }
    #expect(output == text)
}

@Test func seekingCannotEscapeSelectionOrReadSkippedCode() {
    let code = NSRange(location: 4, length: 3)
    let reading = Reading([Passage(id: "m", text: "One xxx two", code: [code])], policy: .skip)
    #expect(reading.offset(in: "m", at: 5) == nil)
    #expect(reading.offset(in: "m", at: 8) == 5)
    #expect(reading.offset(in: "other", at: 8) == nil)
}
