import Foundation
import Testing
import struct ReaderCore.Reading
@testable import ChatGPTAccess

private func leaf(_ id: String, _ text: String) -> Node {
    Node(id: id, role: "AXStaticText", text: text)
}

private func code(_ id: String, _ text: String) -> Node {
    Node(id: id + "-wrapper", role: "AXGroup", classes: ["CodeBlock-test"], children: [leaf(id, text)])
}

private func capture(_ blocks: [Node], id: String = "reply", role: ChatRole = .assistant,
                     pane: ChatPane = .main) throws -> Passage {
    let transcript = Transcript(turns: [.init(id: id, role: role, content: blocks)], streaming: false, pane: pane)
    return try #require(transcript.passages.first)
}

@Test func unchangedWordsKeepAcceptedOffsetsAcrossUnrelatedRefreshes() throws {
    let opening = leaf("opening", "First.")
    let body = Node(id: "body", role: "AXGroup", children: [
        Node(id: "url", role: "AXLink", children: [leaf("caption", "Guide")]),
        leaf("target", " 🌲 trail.")
    ])
    let original = try capture([opening, code("sample", "a()\nb()"), body, leaf("end", "End.")]).message
    let reading = Reading([.init(id: original.id, text: original.text, code: original.codeRanges)], policy: .skip)
    let spoken = (reading.text as NSString).range(of: "trail.")
    let word = try #require(reading.source(for: spoken)).range
    let sentence = (original.text as NSString).range(of: "Guide 🌲 trail.")
    let marker = SpokenRange(message: original, word: word, sentence: sentence, follow: true)
    let viewport = CGRect(x: 0, y: 0, width: 400, height: 200)

    // Include a role loss, an edited opening, a regrouped sample and a
    // truncated suffix. Neither the accepted message nor its audio changes.
    let variants = [
        [opening, code("sample", "Plain text\na()\nb()"), body],
        [opening, leaf("sample", "a()"), body, leaf("end", "Edited.")],
        [leaf("opening", "Changed."), code("left", "a()"), code("right", "b()"), body],
        [body]
    ]
    for blocks in variants {
        let fresh = try capture(blocks)
        #expect(!fresh.contains(original))
        let mapped = try #require(fresh.geometry(for: original))
        let link = try #require(mapped.runs.first { $0.isLink })
        #expect(link.range == (original.text as NSString).range(of: "Guide"))
        let run = try #require(mapped.runs.first { $0.sourceID == "target" })
        let local = try #require(run.localRange(for: word))
        #expect(local == NSRange(location: 4, length: 6))
        #expect(reading.offset(in: original.id, at: run.messageOffset(for: local.location)) == spoken.location)

        var highlight = ScrollingHighlight()
        for y: CGFloat in [100, 54, 75] {
            func frame(_ id: String, _ range: NSRange) -> CGRect {
                let x: CGFloat = id == "caption" ? 0 : 50
                return CGRect(x: x + CGFloat(range.location) * 10, y: y, width: CGFloat(range.length) * 10, height: 17)
            }
            let result = highlight.resolve(marker, in: mapped, viewport: viewport, bounds: frame)
            guard case .positioned(let words, let lines) = result, let box = words.first else {
                Issue.record("Lost the active word after an unrelated edit")
                return
            }
            #expect(box == frame("target", local))
            #expect(lines.contains { $0.contains(box) })
            let hit = run.wordHit(at: CGPoint(x: box.midX, y: box.midY), in: " 🌲 trail.", message: mapped.message,
                                  frame: frame("target", NSRange(location: 0, length: 10)),
                                  previous: nil, native: local)
            #expect(hit?.offset == word.location)
            let label = NSRange(location: 0, length: 5)
            #expect(link.wordHit(at: CGPoint(x: 20, y: y + 5), in: "Guide", message: mapped.message,
                                 frame: frame("caption", label), previous: nil, native: label) == nil)
        }
    }
}

@Test func repeatedTextRequiresTheOriginalUniqueLeafAndRecoversAfterTemporaryLoss() throws {
    let first = leaf("first", "Repeat.")
    let second = leaf("second", "Repeat.")
    let original = try capture([first, code("code", "a()"), second]).message
    let active = (original.text as NSString).range(of: "Repeat.", options: .backwards)
    let variants: [([Node], Bool)] = [
        ([first, second], true),
        ([first], false),
        ([first, leaf("third", "Repeat.")], false),
        ([first, second, second], false),
        ([first, leaf("second", "Edited.")], false),
        ([first, code("second", "Repeat.")], false),
        ([first, Node(id: "url", role: "AXLink", children: [second])], false),
        ([second], true)
    ]
    for (blocks, available) in variants {
        let fresh = try capture(blocks)
        let mapped = try #require(fresh.geometry(for: original))
        let sources = mapped.runs.filter { $0.localRange(for: active) != nil }
        #expect(sources.map(\.sourceID) == (available ? ["second"] : []))
        #expect(!sources.contains { $0.sourceID == "first" })
    }
    let duplicate = try capture([first, first])
    let single = try capture([first])
    #expect(duplicate.geometry(for: duplicate.message)?.runs.isEmpty == true)
    #expect(single.geometry(for: duplicate.message)?.runs.isEmpty == true)
}

@Test func unchangedRawTextCannotMoveProseIntoCodeTablesLinksOrOtherOccurrences() throws {
    let active = leaf("active", "Repeat.")
    let other = leaf("other", "Repeat.")
    let accepted = try capture([active, other]).message
    let table = Node(id: "table", role: "AXTable", children: [
        Node(id: "row", role: "AXRow", children: [Node(id: "cell", role: "AXCell", children: [active])])
    ])
    for changed in [code("active", "Repeat."), table, Node(id: "url", role: "AXLink", children: [active])] {
        let fresh = try capture([changed, other])
        #expect(fresh.contains(accepted))
        let mapped = try #require(fresh.geometry(for: accepted))
        #expect(mapped.runs.map(\.sourceID) == ["other"])
        #expect(mapped.runs.first?.range.location == 8)
    }

    let swapped = try capture([other, active])
    let mapped = try #require(swapped.geometry(for: accepted))
    #expect(mapped.runs.map(\.sourceID) == ["active", "other"])
    #expect(mapped.runs[0].messageOffset(for: 0) == 0)
    #expect(mapped.runs[1].messageOffset(for: 0) == 8)

    let shortened = try capture([active]).message
    let shifted = try #require(swapped.geometry(for: shortened))
    #expect(shifted.runs.map(\.sourceID) == ["active"])
    let rebuilt = try capture([leaf("replacement", "Repeat.")])
    #expect(rebuilt.geometry(for: shortened)?.runs.first?.sourceID == "replacement")
}

@Test func matchingPrefixesKeepHitTestingAndFollowWithinTheAcceptedLength() throws {
    let original = try capture([leaf("source", "Start")])
    let fresh = try capture([leaf("source", "Start here"), leaf("next", "More.")])
    let mapped = try #require(fresh.geometry(for: original.message))
    #expect(mapped.runs.map(\.sourceID) == ["source"])
    let run = try #require(mapped.runs.first)
    #expect(run.range == NSRange(location: 0, length: 5))
    let appended = NSRange(location: 6, length: 4)
    #expect(run.localRange(for: appended) == nil)
    #expect(run.wordHit(at: CGPoint(x: 70, y: 8), in: "Start here", message: mapped.message,
                        frame: CGRect(x: 0, y: 0, width: 100, height: 17),
                        previous: nil, native: appended) == nil)
}

@Test(arguments: [false, true])
func overlappingRepeatedLeavesRetainTheirAcceptedOccurrence(appending: Bool) throws {
    let kept = leaf("kept", "Echo.\nEcho.")
    let original = try capture([kept, leaf("old", "Echo.")]).message
    let shifted = try capture([leaf("new", "Echo."), kept] + (appending ? [leaf("tail", "More.")] : []))
    let accepted = appending
        ? try #require(shifted.message.retainingOrigins(from: original, skippingCode: true))
        : original.renewingAnchors(from: shifted.message)
    let mapped = try #require(shifted.geometry(for: accepted))
    let first = try #require(mapped.runs.first { $0.sourceID == "kept" })
    #expect(first.messageOffset(for: 0) == 0)
    #expect(first.messageOffset(for: 6) == 6)
    #expect(!mapped.runs.contains { $0.sourceID == "new" })
    if appending { #expect(mapped.runs.contains { $0.sourceID == "tail" }) }
}

@Test func localRecoveryRejectsChangedEncodingRolesAndUnanchoredText() throws {
    let word = leaf("name", "Café")
    let original = try capture([word, leaf("end", "After.")]).message
    let table = Node(id: "table", role: "AXTable", children: [
        Node(id: "row", role: "AXRow", children: [Node(id: "cell", role: "AXCell", children: [word])])
    ])
    for changed in [leaf("name", "Cafe\u{301}"), leaf("name", "Café again."), table] {
        let fresh = try capture([changed])
        #expect(fresh.geometry(for: original)?.runs.isEmpty == true)
    }
    let unanchored = ChatMessage(id: original.id, role: original.role, text: original.text)
    #expect(original == unanchored)
    #expect(Set([original, unanchored]).count == 1)
    let truncated = try capture([word])
    #expect(truncated.geometry(for: unanchored) == nil)
    let extended = try capture([leaf("replacement", "Café\nAfter. More.")])
    #expect(extended.geometry(for: unanchored)?.runs.first?.sourceID == "replacement")
}

@Test func geometryNeverMovesAcrossPanesSpeakersMessagesOrSelectionLimits() throws {
    let content = [leaf("body", "Take this trail."), leaf("end", "End.")]
    let side = ChatPane.side("tab")
    let original = try capture(content, pane: side)
    let selection = try #require(original.selected("this"))
    let local = try #require(selection.geometry(for: selection.message)).runs.first
    #expect(local?.sourceStart == 5)
    #expect(local?.localRange(for: NSRange(location: 0, length: 20)) == NSRange(location: 5, length: 4))
    #expect(original.geometry(for: selection.message) == nil)
    let replaced = try capture([leaf("replacement", "Take this trail.")], pane: side)
    #expect(replaced.selected("this")?.geometry(for: selection.message) == nil)
    for blocks in [content, [content[0]]] {
        let main = try capture(blocks)
        #expect(main.geometry(for: original.message) == nil)
        #expect(main.selected("this")?.geometry(for: selection.message) == nil)
        let speaker = try capture(blocks, role: .user, pane: side)
        #expect(speaker.geometry(for: original.message) == nil)
        let other = try capture(blocks, id: "other", pane: side)
        #expect(other.geometry(for: original.message) == nil)
    }
}

@Test func previouslySkippedLeavesRemainRecognizableWithoutTheirCodeWrapper() throws {
    let original = try capture([code("sample", "a()")]).message
    let flattened = try capture([leaf("sample", "a(")]).message
    #expect(flattened.exposesSkippedRun(from: original))
    #expect(!original.exposesSkippedRun(from: flattened))
    for next in try [
        capture([code("sample", "a()")]).message,
        capture([leaf("sample", "\n  \t"), leaf("tail", "End.")]).message,
        capture([leaf("another", "a()")]).message,
        capture([leaf("sample", "a()")], role: .user).message,
        capture([leaf("sample", "a()")], id: "another").message,
        capture([leaf("sample", "a()")], pane: .side("other")).message,
        ChatMessage(id: original.id, role: original.role, text: original.text)
    ] {
        #expect(!next.exposesSkippedRun(from: original))
    }
}

private func line(_ children: [Node]) throws -> Passage {
    try capture([Node(id: "line", role: "AXGroup", children: children)])
}

@Test(arguments: [true, false])
func swappedLinkDoesNotReserveAnUnrelatedOccurrence(append: Bool) throws {
    let link = Node(id: "wrapper", role: "AXLink", children: [leaf("a", "Echo.")])
    let plain = leaf("b", "Echo.")
    let extra = Node(id: "end", role: "AXLink", children: [leaf("tail", "Next.")])
    let initial = try capture([link, plain, code("sample", "x()")]).message
    let suffix = [code("sample", "x")] + (append ? [extra] : [])
    let swapped = try capture([plain, link] + suffix)
    let anchored = try #require(swapped.message.retainingOrigins(from: initial, skippingCode: true))
    let restored = try capture([link, plain] + suffix)
    let renewed = anchored.renewingAnchors(from: restored.message)
    let mapped = try #require(restored.geometry(for: renewed))
    #expect(mapped.runs.filter { $0.sourceID == "b" }.map(\.range) == [NSRange(location: 6, length: 5)])
    #expect(mapped.runs.filter(\.isLink).map(\.sourceID) == (append ? ["a", "tail"] : ["a"]))
}

@Test(arguments: ["More.", "🌲 More.", "More. More."])
func aDisplacedLeafCannotAlsoSupplyAnAppendedOccurrence(_ tail: String) throws {
    let full = "Echo. " + tail
    let initial = try capture([leaf("a", full), leaf("b", "Echo.")]).message
    let moved = try capture([leaf("c", full), leaf("a", full)])
    let accepted = try #require(moved.message.retainingOrigins(from: initial, skippingCode: true))
    let first = NSRange(location: 6, length: tail.utf16.count)
    let second = NSRange(location: full.utf16.count + 7, length: tail.utf16.count)
    let uncertain = try #require(moved.geometry(for: accepted))
    for range in [first, second] {
        #expect(uncertain.runs.allSatisfy { $0.localRange(for: range) == nil })
    }
    let restored = try capture([leaf("a", full), leaf("b", full)])
    let mapped = try #require(restored.geometry(for: accepted.renewingAnchors(from: restored.message)))
    for (range, id) in [(first, "a"), (second, "b")] {
        let matches = mapped.runs.filter { $0.localRange(for: range) != nil }
        #expect(matches.map(\.sourceID) == [id])
        #expect(matches.first?.messageOffset(for: 6) == range.location)
    }
}

@Test func unchangedWordsSurviveAnIncompleteStyledWord() throws {
    let first = leaf("first", "Start. foo")
    let middle = leaf("middle", "bar")
    let end = leaf("end", "baz End.")
    let accepted = try line([first, middle, end]).message
    let token = (accepted.text as NSString).range(of: "foobarbaz")
    let partial = try #require(line([first, end]).geometry(for: accepted))
    #expect(partial.runs.allSatisfy { $0.localRange(for: token) == nil })
    #expect(partial.runs.first?.messageOffset(for: 0) == 0)
    #expect(partial.runs.last?.sourceStart == 3)
    #expect(partial.runs.last?.messageOffset(for: 4) == (accepted.text as NSString).range(of: "End.").location)
    let restored = try #require(line([first, middle, end]).geometry(for: accepted))
    #expect(restored.runs.compactMap { $0.localRange(for: token)?.length }.reduce(0, +) == token.length)
}

@Test func survivingStyledRunsMustStillFormOneCompleteLiveWord() throws {
    let first = leaf("first", "🌲 Start. foo")
    let last = leaf("last", "bar End.")
    let gap = leaf("gap", " ")
    let accepted = try line([first, last]).message
    let token = (accepted.text as NSString).range(of: "foobar")
    let end = (accepted.text as NSString).range(of: "End.")
    for changed in [[first, gap, last], [first, leaf("extra", "X"), last],
                    [first, leaf("other", "baz "), last]] {
        let mapped = try #require(line(changed).geometry(for: accepted))
        #expect(mapped.runs.allSatisfy { $0.localRange(for: token) == nil })
        #expect(mapped.runs.first?.messageOffset(for: 3) == 3)
        #expect(mapped.runs.last?.localRange(for: end) == NSRange(location: 4, length: 4))
        #expect(mapped.runs.last?.messageOffset(for: 4) == end.location)
    }
    let restored = try #require(line([leaf("lead", "New. "), first, last]).geometry(for: accepted))
    #expect(restored.runs.compactMap { $0.localRange(for: token)?.length } == [3, 3])

    // Removing the original gap must not expose either half of a merged word.
    let separate = try line([first, gap, last]).message
    let merged = try #require(line([first, last]).geometry(for: separate))
    let pair = (separate.text as NSString).range(of: "foo bar")
    #expect(merged.runs.allSatisfy { $0.localRange(for: pair) == nil })
}

@Test func appendedLettersCannotExtendTheLastAcceptedWordUnderItsOldHighlight() throws {
    let first = leaf("first", "Stay foo")
    let last = leaf("last", "bar")
    let original = try line([first, last]).message
    let token = (original.text as NSString).range(of: "foobar")
    for changed in [[first, last, leaf("extra", "s")], [first, leaf("last", "bars")],
                    [leaf("lead", "New. "), first, last, leaf("extra", "s")]] {
        let mapped = try #require(line(changed).geometry(for: original))
        #expect(mapped.runs.allSatisfy { $0.localRange(for: token) == nil })
        #expect(mapped.runs.first?.localRange(for: NSRange(location: 0, length: 4)) == NSRange(location: 0, length: 4))
    }
    let restored = try #require(line([first, last, leaf("extra", " now")]).geometry(for: original))
    #expect(restored.runs.compactMap { $0.localRange(for: token)?.length } == [3, 3])
    let partial = try #require(line([first, last]).selected("oob"))
    let selected = try #require(partial.geometry(for: partial.message))
    #expect(selected.runs.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 1)])
}

@Test func unchangedWordsKeepGeometryAcrossInlineSplitsAndMerges() throws {
    let combined = try line([leaf("body", "First words.")])
    for split in try [line([leaf("body", "First "), leaf("new", "words.")]),
                      line([leaf("new", "First "), leaf("body", "words.")]),
                      line([leaf("one", "First wo"), leaf("two", "rds.")])] {
        for (original, current) in [(combined, split), (split, combined)] {
            let mapped = try #require(current.geometry(for: original.message))
            let word = NSRange(location: 6, length: 6)
            let pieces = mapped.runs.compactMap { $0.localRange(for: word) }
            #expect(pieces.map(\.length).reduce(0, +) == word.length)
            for run in mapped.runs {
                guard let part = run.localRange(for: word) else { continue }
                #expect(NSLocationInRange(run.messageOffset(for: part.location), word))
            }
        }
    }
}
