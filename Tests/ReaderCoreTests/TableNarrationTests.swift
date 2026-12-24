import Foundation
import Testing
@testable import ReaderCore

@Test func tablePreferencesAreIndependentAndPreserveHighlights() throws {
    let source = "Status\nOwner\nIn progress\nAda\nDone" as NSString
    func cell(_ name: String) -> NSRange { source.range(of: name) }
    let table = try #require(TableLayout(headers: [cell("Status"), cell("Owner")], rows: [
        [cell("In progress"), cell("Ada")], [cell("Done"), nil], [nil, nil]
    ]))
    let input = Passage(id: "m", text: source as String, tables: [table])
    func narrate(_ options: TableOptions) -> Reading {
        Reading([input], policy: .read, tables: options)
    }
    #expect(narrate(.init()).text == source as String)
    let intro = "Table with 2 columns and 2 rows.\nColumns: Status, Owner."
    let plain = narrate(.init(announceSize: true))
    let numbered = narrate(.init(announceSize: true, announceRowNumbers: true))
    let repeated = narrate(.init(announceSize: true, repeatColumnNames: true))
    let both = narrate(.init(announceSize: true, announceRowNumbers: true, repeatColumnNames: true))
    #expect(plain.text == intro + "\nIn progress. Ada.\nDone. blank.")
    #expect(numbered.text == intro + "\nRow 1. In progress. Ada.\nRow 2. Done. blank.")
    #expect(repeated.text == intro + "\nStatus: In progress. Owner: Ada.\nStatus: Done. Owner: blank.")
    #expect(both.text == intro + "\nRow 1. Status: In progress. Owner: Ada.\nRow 2. Status: Done. Owner: blank.")
    for reading in [plain, numbered, repeated, both] {
        let highlights = reading.words.compactMap { reading.source(for: $0)?.range }
        #expect(highlights.map(source.substring(with:)) == ["Status", "Owner", "In", "progress", "Ada", "Done"])
        for range in highlights {
            let start = try #require(reading.offset(in: "m", at: range.location))
            let word = try #require(reading.word(at: start))
            #expect(reading.source(for: word)?.range == range)
        }
    }
    let number = (both.text as NSString).range(of: "1.")
    #expect(both.source(for: NSRange(location: number.location, length: 1)) == nil)
    #expect(both.source(for: number) == nil)
    #expect(both.source(for: (both.text as NSString).range(of: "Owner: Ada."))?.range == cell("Ada"))
}

@Test func tableBoundariesAndCodePolicy() throws {
    let source = "🎧 First\nOther\nName\nAda\nBye" as NSString
    let table = try #require(TableLayout(headers: [source.range(of: "Name")], rows: [[source.range(of: "Ada")]]))
    let code = source.range(of: "Other")
    let passage = Passage(id: "m", text: source as String, code: [code], tables: [table])
    let options = TableOptions(announceSize: true, announceRowNumbers: true)
    let stopped = Reading([passage], policy: .stop, tables: options)
    #expect(stopped.text == "🎧 First")
    let skipped = Reading([passage], policy: .skip, tables: options)
    #expect(skipped.text == "🎧 First\n\nTable with 1 column and 1 row.\nColumns: Name.\nRow 1. Ada.\n\nBye")
    for value in ["First", "Name", "Ada", "Bye"] {
        let range = (skipped.text as NSString).range(of: value)
        #expect(skipped.source(for: range)?.range == source.range(of: value))
    }
    let interrupted = Passage(id: "m", text: source as String, code: [source.range(of: "Name")], tables: [table])
    let partial = Reading([interrupted], policy: .skip, tables: options)
    #expect(!partial.text.contains("Name"))
    #expect(!partial.text.contains("Table"))
}

@Test func missingTableHeadersAndRaggedRows() throws {
    let source = "A\nB\nC" as NSString
    let table = try #require(TableLayout(headers: [], rows: [
        [source.range(of: "A"), source.range(of: "B")], [source.range(of: "C")]
    ]))
    let reading = Reading([Passage(id: "m", text: source as String, tables: [table])], policy: .read,
                          tables: .init(repeatColumnNames: true))
    #expect(reading.text == "Columns: Column 1, Column 2.\nColumn 1: A. Column 2: B.\nColumn 1: C. Column 2: blank.")
    #expect(reading.words.compactMap { reading.source(for: $0) }.count == 3)
}

@Test func streamingTableRequiresTheSameRolesAndCellPositions() throws {
    let text = "🌲\nPath\nNorth\nSouth" as NSString
    let path = text.range(of: "Path"), north = text.range(of: "North"), south = text.range(of: "South")
    let pending = try #require(TableLayout(headers: [path], rows: [[north]]))
    let lostHeader = try #require(TableLayout(headers: [], rows: [[path], [north]]))
    #expect(lostHeader.range == pending.range)
    #expect(!lostHeader.preservesCells(of: pending))
    #expect(!pending.preservesCells(of: lostHeader))

    let shifted = try #require(TableLayout(headers: [path], rows: [[nil, north]]))
    #expect(!shifted.preservesCells(of: pending))
    let rows = try #require(TableLayout(headers: [path], rows: [[north], [south]]))
    let merged = try #require(TableLayout(headers: [path], rows: [[north, south]]))
    #expect(!merged.preservesCells(of: rows))
    #expect(!rows.preservesCells(of: merged))
}

@Test func streamingTableCanExtendOnlyAtTheLastOccupiedCell() throws {
    let text = "Path\nNorthwest\nEast\nSouth" as NSString
    let pa = text.range(of: "Pa"), path = text.range(of: "Path")
    let north = text.range(of: "North"), northwest = text.range(of: "Northwest")
    let start = try #require(TableLayout(headers: [pa, nil], rows: []))
    let partial = try #require(TableLayout(headers: [path, nil], rows: [[north, nil]]))
    let full = try #require(TableLayout(headers: [path, nil], rows: [
        [northwest, text.range(of: "East")], [text.range(of: "South")]
    ]))
    #expect(partial.preservesCells(of: start))
    #expect(partial.preservesCells(of: partial))
    #expect(full.preservesCells(of: partial))
    let singleColumn = try #require(TableLayout(headers: [path], rows: [[north]]))
    #expect(full.preservesCells(of: singleColumn))

    let shorter = try #require(TableLayout(headers: [path, nil], rows: [[text.range(of: "Nor"), nil]]))
    #expect(!shorter.preservesCells(of: partial))
    let moved = try #require(TableLayout(headers: [path, nil], rows: [[text.range(of: "orthwest"), nil]]))
    #expect(!moved.preservesCells(of: partial))
    let changedHeader = try #require(TableLayout(headers: [pa, nil], rows: [[north, nil]]))
    #expect(!partial.preservesCells(of: changedHeader))
    let inserted = try #require(TableLayout(headers: [pa, text.range(of: "th")], rows: [[north, nil]]))
    #expect(!inserted.preservesCells(of: changedHeader))
}

@Test(arguments: [true, false], [true, false])
func streamingTableRetainsNewCellPositionsAcrossHeaderLoss(headerOnly: Bool, trailingBlank: Bool) throws {
    let text = "Path\nNorthwest\nEast\nSouth" as NSString
    let path = text.range(of: "Path"), north = text.range(of: "North")
    let northwest = text.range(of: "Northwest"), east = text.range(of: "East"), south = text.range(of: "South")
    let last: [NSRange?] = trailingBlank ? [north, nil] : [north]
    let prior = try #require(TableLayout(headers: headerOnly ? last : [path], rows: headerOnly ? [] : [last]))
    let added: [[NSRange?]] = [[northwest, nil, east], [nil, south]]
    let grid = headerOnly ? added : [[path]] + added
    let capture = try #require(TableLayout(headers: [], rows: grid))
    let recovered = try #require(TableLayout(headers: grid[0], rows: Array(grid.dropFirst())))
    #expect(prior.appendingCells(from: capture) == recovered)
    #expect(recovered.preservesCells(of: prior))
}

@Test func streamingTableDoesNotAnnounceUnfinishedDimensionsOrCells() throws {
    let options = TableOptions(announceSize: true, repeatColumnNames: true)
    func passage(_ text: NSString, rows: [String]) throws -> Passage {
        let layout = try #require(TableLayout(headers: [text.range(of: "Name")],
                                              rows: rows.map { [text.range(of: $0)] }))
        return Passage(id: "m", text: text as String, tables: [layout])
    }
    let tableOnly = try passage("Name\nAda", rows: ["Ada"])
    let waiting = Reading([tableOnly], policy: .read, tables: options, streaming: true)
    #expect(waiting.waitingForTable && waiting.text.isEmpty)
    let literal = Reading([tableOnly], policy: .read, streaming: true)
    #expect(!literal.waitingForTable && literal.text == "Name\nAda")

    let initial = try passage("See below.\nName\nAda", rows: ["Ada"])
    let growing = try passage("See below.\nName\nAda\nJane\n ", rows: ["Ada", "Jane"])
    let completed = try passage("See below.\nName\nAda\nJane\nAfter.", rows: ["Ada", "Jane"])
    let first = Reading([initial], policy: .read, tables: options, streaming: true)
    let second = Reading([growing], policy: .read, tables: options, streaming: true)
    #expect(first.waitingForTable && second.waitingForTable)
    #expect(first.text == "See below." && first.text == second.text)
    let final = Reading([growing], policy: .read, tables: options)
    #expect(!final.waitingForTable)
    #expect(final.text == "See below.\n\nTable with 1 column and 2 rows.\nColumns: Name.\nName: Ada.\nName: Jane.")
    let followed = Reading([completed], policy: .read, tables: options, streaming: true)
    #expect(!followed.waitingForTable && followed.text == final.text + "\n\nAfter.")
}
