import Foundation

public struct TableOptions: Codable, Equatable, Sendable {
    public var announceSize: Bool
    public var announceRowNumbers: Bool
    public var repeatColumnNames: Bool

    public init(announceSize: Bool = false, announceRowNumbers: Bool = false, repeatColumnNames: Bool = false) {
        self.announceSize = announceSize
        self.announceRowNumbers = announceRowNumbers
        self.repeatColumnNames = repeatColumnNames
    }
}

/// Each nonempty cell owns a range in the original message. A nil cell keeps
/// its column position without borrowing text or geometry from another cell.
public struct TableLayout: Hashable, Sendable {
    public let range: NSRange
    private let headers: [NSRange?]
    private let rows: [[NSRange?]]

    public init?(headers: [NSRange?], rows: [[NSRange?]]) {
        let cells = (headers + rows.flatMap { $0 }).compactMap { $0 }
        guard let first = cells.first, let last = cells.last else { return nil }
        var end = 0
        for cell in cells {
            guard cell.length > 0, cell.location >= end, cell.location <= Int.max - cell.length else { return nil }
            end = NSMaxRange(cell)
        }
        range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        self.headers = headers
        self.rows = rows.filter { $0.contains { $0 != nil } }
    }

    /// Partial selections stay literal. Never introduce a column name or a
    /// value from outside the user's selection.
    public func within(selection: NSRange) -> Self? {
        guard NSIntersectionRange(selection, range) == range else { return nil }
        func shifted(_ cell: NSRange?) -> NSRange? {
            cell.map { NSRange(location: $0.location - selection.location, length: $0.length) }
        }
        return Self(headers: headers.map(shifted), rows: rows.map { $0.map(shifted) })
    }

    /// Both layouts use the same section-relative UTF-16 offsets. The caller
    /// checks the text prefix. Here each cell must keep its role and position,
    /// even if the table's overall range stayed the same.
    func preservesCells(of prior: TableLayout, allowHeaderPromotion: Bool = false) -> Bool {
        // The first row can acquire header metadata while the table is
        // still withheld. Compare every physical cell in the same grid.
        if allowHeaderPromotion, prior.headers.isEmpty, !headers.isEmpty,
           let grid = Self(headers: [], rows: [headers] + rows) {
            return grid.preservesCells(of: prior)
        }
        let end = NSMaxRange(prior.range)
        func preserves(_ old: [NSRange?], in cells: [NSRange?]) -> Bool {
            guard cells.count >= old.count else { return false }
            for (column, cell) in cells.enumerated() {
                guard column < old.count, let previous = old[column] else {
                    // A blank can fill or a column can appear only at the tail.
                    if let cell, cell.location < end { return false }
                    continue
                }
                if cell == previous { continue }
                guard let cell, NSMaxRange(previous) == end,
                      cell.location == previous.location, cell.length > previous.length else { return false }
            }
            return true
        }
        return rows.count >= prior.rows.count && preserves(prior.headers, in: headers)
            && zip(prior.rows, rows).allSatisfy { preserves($0, in: $1) }
    }

    func endsPassage(in source: NSString) -> Bool {
        source.substring(from: NSMaxRange(range)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A conflicting capture can still show which cells were appended
    /// to the last row and which started a new row. Join at the last
    /// known cell so a missing header cannot shift the body row numbers.
    func appendingCells(from capture: Self) -> Self {
        var last = rows.last ?? headers
        let grid = [capture.headers] + capture.rows
        guard let column = last.lastIndex(where: { $0 != nil }), let cell = last[column],
              let row = grid.firstIndex(where: { cells in
                  cells.indices.contains(column) && cells[column]?.location == cell.location
              }), let observed = grid[row][column], observed.length >= cell.length else { return self }
        last[column] = observed
        for index in grid[row].indices where index > column {
            if index < last.count { last[index] = grid[row][index] }
            else { last.append(grid[row][index]) }
        }
        let appended = grid.dropFirst(row + 1)
        if rows.isEmpty { return Self(headers: last, rows: Array(appended)) ?? self }
        return Self(headers: headers, rows: rows.dropLast() + [last] + appended) ?? self
    }

    /// Only the first reading of a header and each original cell get a source.
    /// Generated labels, row numbers and pauses leave the highlight empty.
    func narrate(in text: NSString, options: TableOptions, emit: (String, NSRange?) -> Void) {
        let count = max(headers.count, rows.map(\.count).max() ?? 0)
        if options.announceSize {
            let columns = count == 1 ? "column" : "columns"
            let records = rows.count == 1 ? "row" : "rows"
            emit("Table with \(count) \(columns) and \(rows.count) \(records).\n", nil)
        }
        emit("Columns: ", nil)
        var names = [String]()
        for index in 0..<count {
            let header = index < headers.count ? headers[index] : nil
            let name = header.map(text.substring(with:)) ?? "Column \(index + 1)"
            names.append(name)
            if index > 0 { emit(", ", nil) }
            emit(name, header)
        }
        emit(".", nil)
        for (index, row) in rows.enumerated() {
            emit("\n", nil)
            if options.announceRowNumbers { emit("Row \(index + 1). ", nil) }
            for column in names.indices {
                if column > 0 { emit(" ", nil) }
                if options.repeatColumnNames { emit(names[column] + ": ", nil) }
                let cell = column < row.count ? row[column] : nil
                emit(cell.map(text.substring(with:)) ?? "blank", cell)
                emit(".", nil)
            }
        }
    }
}
