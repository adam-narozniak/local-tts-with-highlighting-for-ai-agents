import Foundation
@testable import ReaderCore
import Testing

private func capture(_ marked: [String], prose: String = "") -> Passage {
    var text = "Start."
    var ranges = [NSRange]()
    for block in marked {
        text += "\n"
        ranges.append(NSRange(location: text.utf16.count, length: block.utf16.count))
        text += block
    }
    if !prose.isEmpty { text += "\n" + prose }
    return Passage(id: "reply", text: text, code: ranges)
}

@Test func streamRefreshHoldsAGrowingSuffixAcrossMarkedWrappers() {
    let start = capture(["let x = 1"])
    let partial = capture(["let", "x"], prose: "= 12\nContinue.")
    let restored = capture(["let x = 12"], prose: "Continue.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: partial, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching)
}

// Independently regroup both sides of the same normalized source. The
// last code token grows while it lacks a role, then returns fully marked.
@Test(arguments: [
    ["let x = 1"], ["let", "x = 1"], ["le\nt x =", "1"], ["l", "e", "t", "x", "=", "1"]
], 1..<6)
func streamRefreshRegroupsGrowingCode(original: [String], split: Int) {
    let source = "letx=1"
    let accepted = capture(["🌲()"] + original)
    let prefix = source.prefix(split).map(String.init)
    let suffix = String(source.dropFirst(split)) + "2"
    let partial = capture(["🌲()"] + prefix, prose: suffix + "\nContinue.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: accepted, to: partial, policy: .skip) == .incomplete)

    // The merged code covers all earlier fragments. Prose may now quote it.
    let restored = capture(["🌲()let x = 12"], prose: "let x = 12 is an example.")
    #expect(evidence.refresh(from: accepted, to: restored, policy: .skip) == .matching)
}

@Test func streamRefreshCountsRepeatedCodeAcrossMergedLines() {
    let accepted = capture(["call()", "call()"])
    let partial = capture(["ca", "ll()"], prose: "call()\nContinue.")
    let restored = capture(["call()call()"], prose: "call() is an example.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: accepted, to: partial, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: accepted, to: restored, policy: .skip) == .matching)
}

// Generate all partitions of the same block, then expose its suffix as
// prose. No character in the marked prefix can cover two occurrences.
@Test(arguments: [["call();", "other();", "call();"], ["a", "a", "a", "a"],
                  ["a", "b", "a", "b"], ["a();", "b();", "b();", "a();"]], [false, true])
func streamRefreshNeedsDistinctCoverageForRewrappedLines(_ tokens: [String], changedOpening: Bool) {
    func partitions(_ pieces: ArraySlice<String>) -> [[String]] {
        (0..<(1 << (pieces.count - 1))).map { split in
            var lines = [String]()
            for (index, token) in pieces.enumerated() {
                if index == 0 || split & (1 << (index - 1)) != 0 { lines.append(token) }
                else { lines[lines.count - 1] += token }
            }
            return lines
        }
    }
    let before = changedOpening ? ["old();"] : []
    let after = changedOpening ? ["x();"] : []
    for original in partitions(tokens[...]) {
        let accepted = capture(before + original)
        for split in 1..<tokens.count {
            for marked in partitions(tokens.prefix(split)) {
                let tail = tokens.dropFirst(split).joined() + "\nContinue."
                let partial = capture(after + marked, prose: tail)
                var evidence = StreamEvidence()
                #expect(evidence.refresh(from: accepted, to: partial, policy: .skip) == .incomplete)
                let restored = capture(after + [tokens.joined()], prose: tail)
                #expect(evidence.refresh(from: accepted, to: restored, policy: .skip) == .matching)
            }
        }
    }
}

@Test(arguments: ["Path", "North", "Path\nNor"])
func streamRefreshTableFragmentsKeepTheirSurroundingProse(_ fragment: String) throws {
    func message(_ body: String, introduction: String = "Start.", more: String = "") throws -> Passage {
        let text = introduction + "\n" + body + "\nContinue." + more
        let source = text as NSString
        let parts = body.components(separatedBy: "\n")
        let table = try #require(TableLayout(headers: [source.range(of: parts[0])],
                                             rows: parts.dropFirst().map { [source.range(of: $0)] }))
        return Passage(id: "reply", text: text, tables: [table])
    }
    var evidence = StreamEvidence()
    let start = try message("Path\nNorth")
    let held = try message(fragment)
    let restored = try message("Path\nNorth", more: " More.")
    let tables = TableOptions(announceSize: true)
    #expect(evidence.refresh(from: start, to: held, policy: .skip, tables: tables) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip, tables: tables) == .matching)
    let edit = try message(fragment, introduction: "Edited.")
    #expect(evidence.refresh(from: start, to: edit, policy: .skip, tables: tables) == .ended)
}

@Test(arguments: ["", "Path\n", "North\n", "Path\nNor\n", "Path\nSouth\n"], ["", " More."])
func streamRefreshRecoversWhenATableDisappearsBetweenParagraphs(_ fragment: String, more: String) throws {
    let text = "Start.\nPath\nNorth\nContinue."
    let source = text as NSString
    let table = try #require(TableLayout(headers: [source.range(of: "Path")], rows: [[source.range(of: "North")]]))
    let start = Passage(id: "reply", text: text, tables: [table])
    let missing = Passage(id: start.id, text: "Start.\n" + fragment + "Continue." + more)
    let restored = Passage(id: start.id, text: text + " More.", tables: [table])
    for tables in [TableOptions(), TableOptions(announceSize: true)] {
        var evidence = StreamEvidence()
        let status = evidence.refresh(from: start, to: missing, policy: .skip, tables: tables)
        #expect(status == (fragment.contains("South") ? .ended : .incomplete))
        #expect(evidence.refresh(from: start, to: restored, policy: .skip, tables: tables) == .matching)
    }
}

@Test func streamRefreshRejectsAnUnmarkedLineAlsoInsideAnotherToken() {
    let partial = capture(["prefix()"], prose: "x\nContinue.")
    for first in ["prefix()", "old()"] {
        let accepted = capture([first, "x"])
        var evidence = StreamEvidence()
        #expect(evidence.refresh(from: accepted, to: partial, policy: .skip) == .incomplete)
    }
}

@Test(arguments: [false, true], [false, true])
func streamRefreshDoesNotPromoteMissingInteriorRows(changedCode: Bool, trailingProse: Bool) throws {
    func message(_ code: String, rows: [String], split: Bool = false, more: String = "") throws -> Passage {
        let body = (["Start.", code, "Path"] + rows + (trailingProse ? ["Continue."] : [])).joined(separator: "\n")
        let source = body as NSString
        let table = try #require(TableLayout(headers: [source.range(of: "Path")],
                                             rows: rows.map { [source.range(of: $0)] }))
        let marks = split ? code.components(separatedBy: "\n") : [code]
        return Passage(id: "reply", text: body + more, code: marks.map { source.range(of: $0) }, tables: [table])
    }
    let rows = ["North", "East", "South"]
    let tables = TableOptions(announceSize: true)
    for split in [true, false] {
        var evidence = StreamEvidence()
        let full = try message("A()\nB()", rows: rows, split: split)
        for more in ["", "\nMore."] {
            for fragment in [["South"], ["North", "South"], ["East"]] {
                let cut = try message(changedCode ? "x" : "A()\nB()", rows: fragment, split: !split, more: more)
                let flattened = Passage(id: cut.id, text: cut.text, code: cut.code)
                #expect(evidence.refresh(from: full, to: flattened, policy: .skip, tables: tables) == .incomplete)
                #expect(evidence.refresh(from: full, to: cut, policy: .skip, tables: tables) == .incomplete)
            }
        }
        let final = try message("A()\nB()", rows: rows, split: split, more: "\nMore.")
        #expect(evidence.refresh(from: full, to: final, policy: .skip, tables: tables) == .matching)
        let edited = try message("A()\nB()", rows: ["North", "West"], split: split, more: "\nMore.")
        #expect(evidence.refresh(from: full, to: edited, policy: .skip, tables: tables) == .ended)
    }
}

@Test(arguments: ["x", "Next.", "call()"])
func streamRefreshKeepsEarlierCodeChangesBeforeAcceptedProse(_ line: String) {
    let start = capture(["A()", line], prose: "After.")
    let next = capture(["A()"], prose: "After. Next. Try call() again.")
    var evidence = StreamEvidence()
    let shortened = capture(["A()"], prose: "After.")
    #expect(evidence.refresh(from: start, to: next, policy: .skip) == .matching)
    evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: shortened, policy: .skip) == .matching)
    #expect(evidence.refresh(from: shortened, to: next, policy: .skip) == .matching)
}

@Test(arguments: ["B()", "B()\nC()", "B()\nC()\nContinue."])
func streamRefreshDoesNotUseAnExposedCodeLineAsTheAcceptedQuotation(_ tail: String) {
    var evidence = StreamEvidence()
    let start = capture(["A()", "B()", "C()"], prose: "B()")
    let held = capture(["A()"], prose: tail)
    let restored = capture(["A()", "B()", "C()"], prose: "B() is a call.")
    #expect(evidence.refresh(from: start, to: held, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching)
}

@Test(arguments: 1...8, [false, true])
func streamRefreshCannotExposeSkippedTextBeforeRepeatedProse(count: Int, appended: Bool) {
    let quote = Array(repeating: "B()", count: count).joined(separator: "\n")
    let tail = quote + (appended ? "\nContinue." : "")
    let initial = capture(["A()", "B()"], prose: quote)
    let held = capture(["A()"], prose: "B()\n" + tail)
    let final = capture(["A()", "B()"], prose: tail)
    #expect(held.text == final.text)
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: initial, to: held, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: initial, to: final, policy: .skip) == .matching)
}

@Test(arguments: ["grid", "id"], ["", "A()\n", "A()\nB()\n"])
func streamRefreshTableOccurrencesIgnoreSkippedText(_ code: String, prefix: String) throws {
    func message(_ block: String, more: Bool) throws -> Passage {
        let text = "Start.\n" + block + "\nid" + (more ? "\nNorth\nContinue." : "")
        let source = text as NSString
        let rows: [[NSRange?]] = more ? [[source.range(of: "North")]] : []
        let layout = try #require(TableLayout(headers: [source.range(of: "id", options: .backwards)], rows: rows))
        return Passage(id: "reply", text: text, code: [source.range(of: block)], tables: [layout])
    }
    let start = try message(prefix + code, more: false)
    let next = try message("x", more: true)
    var evidence = StreamEvidence()
    let partial = try message(code, more: false)
    let flattened = Passage(id: start.id, text: partial.text, tables: partial.tables)
    #expect(evidence.refresh(from: start, to: flattened, policy: .skip, tables: .init(announceSize: true)) == .incomplete)
    #expect(evidence.refresh(from: start, to: next, policy: .skip, tables: .init(announceSize: true)) == .matching)
}

@Test(arguments: ["A", "A(x)", "A longer call()"], ["B()", "B()\nB()"])
func streamRefreshKeepsAnIntactMarkedQuoteAfterEarlierCodeChanges(_ first: String, quote: String) {
    let start = capture(["A()", quote], prose: quote)
    let changed = capture([first, quote], prose: quote + " is a call.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: changed, policy: .skip) == .matching)
    let same = capture([first, quote], prose: quote)
    #expect(start.sameProse(as: same))
    let lost = capture([first], prose: quote + "\n" + quote)
    #expect(evidence.refresh(from: start, to: lost, policy: .skip) == .incomplete)
}

@Test(arguments: ["A()", "B()", "C()"])
func streamRefreshRestoresQuotedCodeAfterAnInteriorRoleReturns(_ quote: String) {
    let start = capture(["A()", "B()", "C()"])
    let source = start.text as NSString
    let held = Passage(id: "reply", text: start.text, code: [source.range(of: "A()"), source.range(of: "C()")])
    let restored = capture(["A()", "B()", "C()"], prose: quote + " is a call.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: held, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching)
}

@Test(arguments: 1..<8, ["print", "(x)", "print(x)"])
func streamRefreshRestoresRewrappedCodeAfterAnInteriorRoleReturns(split: Int, quote: String) {
    let line = "print(x)"
    let start = capture(["A()", "B()", line])
    let parts = [String(line.prefix(split)), String(line.dropFirst(split))]
    let partial = capture(["A()", "B()"] + parts)
    let held = Passage(id: "reply", text: partial.text, code: [partial.code[0]] + partial.code.suffix(2))
    let restored = capture(["A()", "B()", line], prose: "Use " + quote + " here.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: held, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching)
}

@Test func streamRefreshTableAnchorCanOverlapAnEarlierProseMatch() throws {
    let start = capture(["A()", "B()"])
    let flat = capture(["A()", "B()"], prose: "Done\nDone\nDone")
    let last = (flat.text as NSString).range(of: "Done", options: .backwards)
    let table = try #require(TableLayout(headers: [NSRange(location: last.location - 5, length: 4)], rows: [[last]]))
    let held = Passage(id: "reply", text: flat.text, code: [flat.code[0]], tables: [table])
    let final = Passage(id: "reply", text: flat.text, code: flat.code, tables: [table])
    let tables = TableOptions(announceSize: true)
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: held, policy: .skip, tables: tables) == .incomplete)
    #expect(evidence.refresh(from: start, to: flat, policy: .skip, tables: tables) == .incomplete)
    #expect(evidence.refresh(from: start, to: final, policy: .skip, tables: tables) == .matching)
}

@Test(arguments: [false, true])
func streamRefreshCannotUseALaterCopyToReleaseAHeldCodeLine(rewrapped: Bool) throws {
    let intro = "Start.\nPath\nNorth"
    let table = try #require(TableLayout(headers: [(intro as NSString).range(of: "Path")],
                                         rows: [[(intro as NSString).range(of: "North")]]))
    let start = Passage(id: "reply", text: intro, tables: [table])
    let line = "sample()"
    let partial = intro + "\n" + line
    let held = Passage(id: start.id, text: partial, code: [(partial as NSString).range(of: line)])
    let text = intro + "\n" + (rewrapped ? "sam\nple()" : line) + "\nContinue.\n" + line
    let later = (text as NSString).range(of: line, options: .backwards)
    let shifted = Passage(id: start.id, text: text, code: [later], tables: [table])
    let earlier = NSRange(location: intro.utf16.count + 1, length: line.utf16.count + (rewrapped ? 1 : 0))
    let final = Passage(id: start.id, text: text, code: [earlier, later], tables: [table])
    let tables = TableOptions(announceSize: true)
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: held, policy: .skip, tables: tables) == .incomplete)
    #expect(evidence.refresh(from: start, to: shifted, policy: .skip, tables: tables) == .incomplete)
    #expect(evidence.refresh(from: start, to: final, policy: .skip, tables: tables) == .matching)
}

@Test(arguments: ["Plain textsecret()", "Plain textsecret()Other", "Plain textse\ncret()"])
func streamRefreshKeepsFlattenedLabelsWithTheirCode(_ fragment: String) {
    var evidence = StreamEvidence()
    let start = capture(["A()", "secret()"])
    let partial = capture(["A()"], prose: fragment + "\nContinue.")
    let final = capture(["A()\nsecret()"], prose: "Continue.")
    #expect(evidence.refresh(from: start, to: partial, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: final, policy: .skip) == .matching)
}

@Test(arguments: 1..<13, ["", "Plain text", "Other title\n"])
func streamRefreshSeparatesARewrappedSuffixFromItsLabel(split: Int, label: String) {
    let line = "print(secret)"
    let start = capture([line])
    let exposed = label + line.dropFirst(split) + "\nContinue."
    let held = capture([String(line.prefix(split))], prose: exposed)
    let restored = capture([line], prose: "Continue.")
    var evidence = StreamEvidence()
    #expect(evidence.refresh(from: start, to: held, policy: .skip) == .incomplete)
    #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching)
}

@Test(arguments: ["", "Plain text", "Other title\n"])
func streamRefreshKeepsAnyPartOfTheSameLineOutOfProse(label: String) {
    let line = "print(secret)"
    let start = capture(["A()", line])
    let restored = capture(["A()", line], prose: "Continue.")
    for lower in 0..<line.count {
        for upper in (lower + 1)...line.count {
            let prefix = String(line.prefix(lower))
            let suffix = String(line.dropFirst(upper))
            let opening = capture(prefix.isEmpty ? ["A()"] : ["A()", prefix])
            let exposed = label + line.dropFirst(lower).prefix(upper - lower)
            let text = opening.text + "\n" + exposed + "\n" + suffix + "\nContinue."
            var marks = opening.code
            if !suffix.isEmpty {
                marks.append(NSRange(location: opening.text.utf16.count + exposed.utf16.count + 2, length: suffix.utf16.count))
            }
            let held = Passage(id: start.id, text: text, code: marks)
            var evidence = StreamEvidence()
            #expect(evidence.refresh(from: start, to: held, policy: .skip) == .incomplete, "\(lower)..<\(upper)")
            #expect(evidence.refresh(from: start, to: restored, policy: .skip) == .matching, "\(lower)..<\(upper)")
        }
    }
}
