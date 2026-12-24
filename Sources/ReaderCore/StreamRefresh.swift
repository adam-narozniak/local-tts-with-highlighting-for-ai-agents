import Foundation

/// A conflicting edit closes the stream. Missing evidence leaves the
/// accepted source untouched until discovery can supply a complete capture.
package enum StreamRefresh { case ended, incomplete, matching }

/// Stop at code has one terminal boundary. A scan that cannot yet release
/// an earlier table can still establish that boundary. Only reuse it over
/// the same UTF-16 prefix. A changed prefix needs a fresh marked block.
package struct CodeStop {
    private var prefix: String?
    private var pendingTablePrefix: String?

    package init() {}

    package mutating func observe(_ passage: Passage, after accepted: Passage) {
        guard let block = passage.code.first, block.length > 0, Range(block, in: passage.text) != nil else { return }
        let next = (passage.text as NSString).substring(to: block.location)
        // A missing row can move the code marker inside a trusted table.
        // Keep the accepted cells, but release nothing beyond them until
        // the code marker is observed with the table intact.
        if !passage.text.utf16.starts(with: accepted.text.utf16),
           let table = accepted.tables.last(where: { NSLocationInRange(block.location, $0.range) }),
           let range = Range(table.range, in: accepted.text) {
            pendingTablePrefix = String(accepted.text[..<range.upperBound])
            return
        }
        if let prefix, next.utf16.starts(with: prefix.utf16) { return }
        prefix = next
    }

    package func applying(to passage: Passage) -> Passage? {
        guard let prefix = prefix ?? pendingTablePrefix else { return passage }
        let length = prefix.utf16.count
        if prefix.utf16.starts(with: passage.text.utf16) { return passage }
        guard passage.text.utf16.starts(with: prefix.utf16) else { return nil }
        let stop = NSRange(location: length, length: passage.text.utf16.count - length)
        guard Range(stop, in: passage.text) != nil else { return nil }
        return Passage(id: passage.id, text: passage.text, code: [stop], tables: passage.tables)
    }
}

extension Passage {
    /// A completed turn may only move the coordinates of the same prose
    /// and cells. Keep every occurrence on its own side of each code gap.
    package func sameProse(as next: Passage) -> Bool {
        guard id == next.id else { return false }
        let old = sections(skippingCode: true), new = next.sections(skippingCode: true)
        return old.elementsEqual(new) {
            $0.prose.utf16.elementsEqual($1.prose.utf16) && $0.tables == $1.tables
                && !$0.ambiguousBoundary(in: $1)
        }
    }

    /// Each section is the prose after a contiguous skipped region. Empty
    /// opening and closing prose are significant. Whitespace between adjacent
    /// code ranges belongs to the gap, regardless of split/merged wrappers.
    package func proseRanges(skippingCode: Bool) -> [NSRange] {
        var start = 0
        let gaps = skippingCode ? skippedRegions : []
        return (gaps + [NSRange(location: text.utf16.count, length: 0)]).map { gap in
            defer { start = NSMaxRange(gap) }
            return NSRange(location: start, length: gap.location - start)
        }
    }

    fileprivate var skippedRegions: [NSRange] {
        let source = text as NSString
        var gaps = [NSRange]()
        for block in code {
            let start = gaps.last.map(NSMaxRange) ?? 0
            guard block.location >= start, block.length > 0, block.length <= source.length - block.location else { continue }
            let space = NSRange(location: start, length: block.location - start)
            if let prior = gaps.last, source.substring(with: space).allSatisfy(\.isWhitespace) {
                gaps[gaps.count - 1] = NSUnionRange(prior, block)
            } else {
                gaps.append(block)
            }
        }
        return gaps
    }

    /// Align unchanged lines in order when code roles disappear. Earlier
    /// lines can vanish in the same scan, so their absolute offsets and
    /// the ordinals of labels inside those lines are no longer reliable.
    fileprivate func excludePriorCode(from prose: inout IndexSet, accepted: Passage) {
        let gaps = accepted.skippedRegions
        let common = zip(accepted.text.utf16, text.utf16).prefix(while: ==).count
        for gap in gaps where NSMaxRange(gap) <= common {
            prose.remove(integersIn: gap.location..<NSMaxRange(gap))
        }
        guard let last = gaps.last, NSMaxRange(last) > common else { return }
        let prior = accepted.text.split(whereSeparator: \.isNewline)
        let current = text.split(whereSeparator: \.isNewline)
        var old = IndexSet(integersIn: prior.indices)
        var new = IndexSet(integersIn: current.indices)
        for change in current.difference(from: prior) {
            switch change {
            case .remove(let offset, _, _): old.remove(offset)
            case .insert(let offset, _, _): new.remove(offset)
            }
        }
        var marked = IndexSet()
        for block in gaps { marked.insert(integersIn: block.location..<NSMaxRange(block)) }
        for (i, j) in zip(old, new) {
            let before = NSRange(prior[i].startIndex..<prior[i].endIndex, in: accepted.text)
            guard marked.contains(integersIn: before.location..<NSMaxRange(before)) else { continue }
            let after = NSRange(current[j].startIndex..<current[j].endIndex, in: text)
            guard !tables.contains(where: { NSIntersectionRange(after, $0.range).length > 0 }) else { continue }
            prose.remove(integersIn: after.location..<NSMaxRange(after))
        }
    }

    fileprivate func sections(skippingCode: Bool) -> [Section] {
        let source = text as NSString
        var start = 0
        return proseRanges(skippingCode: skippingCode).map { range in
            let previous = NSRange(location: start, length: range.location - start)
            start = NSMaxRange(range)
            let literal = source.substring(with: range)
            let cells = tables.compactMap { $0.within(selection: range) }
            // An empty separator can become part of the next skipped gap.
            // Keep all other UTF-16 units, including spaces in pending cells.
            let prose = cells.isEmpty && literal.allSatisfy(\.isWhitespace) ? "" : literal
            return Section(code: source.substring(with: previous), prose: prose, tables: cells)
        }
    }
}

/// Positive structural evidence belongs to a stream, independently of whether
/// an entire capture can be accepted. A newly seen block may have lost
/// its role and all node IDs by the time an unrelated table recovers.
package struct StreamEvidence {
    private var provisionalCode = Set<LiteralOccurrence>()
    private var observedTables = [TableObservation]()

    package init() {}

    package mutating func refresh(from previous: Passage, to next: Passage, policy: CodePolicy,
                                  tables: TableOptions = .init()) -> StreamRefresh {
        guard previous.id == next.id else { return .ended }
        let old = previous.sections(skippingCode: policy == .skip)
        let new = next.sections(skippingCode: policy == .skip)
        // A shorter view of the same trailing code supplies no new
        // evidence. Keep the intact region as the source of truth, so
        // fragments never acquire independent identities in the stream.
        if old.count == new.count, let prior = old.last, let tail = new.last,
           prior.prose.isEmpty, tail.prose.isEmpty, prior.code.utf16.count > tail.code.utf16.count,
           prior.code.contains(tail.code), old.dropLast().elementsEqual(new.dropLast()) {
            return .incomplete
        }
        let missing = uncoveredLines(previous: old, current: new)
        func exposes(_ lines: [String], in index: Int, after start: Int) -> Bool {
            let following = index + 1 < new.count ? new[index + 1].code : ""
            return new[index].exposes(lines, after: start, before: following)
        }
        let narrate = tables != TableOptions()
        if narrate && observedTables.isEmpty { _ = observeTables(in: previous, policy: policy) }
        let tablesIntact = !narrate || observeTables(in: next, policy: policy, accepted: previous)
        for (index, accepted) in old.enumerated() {
            guard new.indices.contains(index) else { return .incomplete }
            let candidate = new[index]
            let last = index == old.count - 1
            let before = accepted.prose.utf16, after = candidate.prose.utf16
            guard after.starts(with: before) else {
                if before.starts(with: after) || exposes(missing.all, in: index, after: 0)
                    || !accepted.hasTableRoles(in: candidate) && accepted.containsTableFragment(candidate) {
                    return .incomplete
                }
                return .ended
            }
            if !last && after.count != before.count { return .incomplete }
            if narrate && !accepted.hasTableRoles(in: candidate, trailing: last) { return .incomplete }
            if accepted.ambiguousBoundary(in: candidate) { return .incomplete }
            if last && exposes(missing.pending, in: index, after: before.count) { return .incomplete }
        }
        for index in new.indices.dropFirst(old.count) where exposes(missing.pending, in: index, after: 0) {
            return .incomplete
        }
        return tablesIntact ? .matching : .incomplete
    }

    // Count occurrences in the source, including flattened tables. An
    // earlier table can lose its roles while a later one first appears.
    private mutating func observeTables(in passage: Passage, policy: CodePolicy, accepted: Passage? = nil) -> Bool {
        guard !passage.tables.isEmpty else { return observedTables.isEmpty }
        let source = passage.text as NSString
        // A missing wrapper cannot turn known code into another
        // occurrence of a table header.
        var prose = IndexSet(integersIn: 0..<source.length)
        if policy == .skip {
            for block in passage.skippedRegions { prose.remove(integersIn: block.location..<NSMaxRange(block)) }
            if let accepted, !accepted.code.isEmpty {
                passage.excludePriorCode(from: &prose, accepted: accepted)
            }
        }
        let ranges = prose.rangeView.map { NSRange($0) }
        let tables = passage.tables.filter { table in
            ranges.contains { NSIntersectionRange($0, table.range) == table.range }
        }
        // A partial scan may describe a header as a body row. A restored
        // layout establishes the roles for its entire range, including
        // weaker observations of fragments inside it.
        var fresh = tables
        var restored = IndexSet()
        var pending = [TableObservation]()
        for var prior in observedTables.sorted(by: { $0.extent > $1.extent }) {
            guard let range = prior.range(in: source, prose: ranges) else {
                // Losing an interior row makes the remaining cells
                // noncontiguous in the trusted text. A capture in the
                // same prose slot cannot establish a second table there.
                fresh.removeAll { prior.occupies($0, in: prose) }
                pending.append(prior)
                continue
            }
            let span = range.location..<NSMaxRange(range)
            if restored.contains(integersIn: span) { continue }
            let candidates = tables.filter { $0.range.location == range.location && $0.range.length >= range.length }
            if let table = candidates.max(by: { $0.range.length < $1.range.length }),
               let local = table.within(selection: table.range) {
                if local.preservesCells(of: prior.layout, allowHeaderPromotion: prior.trailing) {
                    restored.insert(integersIn: span)
                    continue
                }
                prior.recordGrowth(local, at: table.range, in: source, prose: ranges)
            }
            pending.append(prior)
            fresh.removeAll { NSIntersectionRange($0.range, range).length > 0 }
        }
        observedTables = pending + fresh.compactMap { TableObservation($0, in: source, prose: prose) }
        return pending.isEmpty
    }

    private mutating func uncoveredLines(previous: [Section], current: [Section]) -> (all: [String], pending: [String]) {
        guard previous.count > 1 || current.count > 1 || !provisionalCode.isEmpty else { return ([], []) }
        let accepted = CodeCapture(previous), fresh = CodeCapture(current)
        // Once accepted, the ordered check below owns this evidence.
        provisionalCode = provisionalCode.filter { !accepted.covers($0) }
        var pending = provisionalCode.filter { !fresh.covers($0) }.map(\.literal)
        var missing = pending

        // Consume each accepted block in source order. The cursor consumes
        // every matched UTF-16 unit exactly once, independent of wrapping
        // and of changes to earlier lines. A new gap starts a new cursor.
        var regions = current.map { MarkedRegion($0.code.significantLines) }
        for line in accepted.lines {
            let index = line.region
            if regions.indices.contains(index), regions[index].consume(line.text) { continue }
            missing.append(line.text)
            if previous[index].prose.isEmpty {
                pending.append(line.text)
            }
        }

        // A block followed by accepted prose is closed. While the prose
        // leading up to it still matches, a larger wrapper in that slot
        // cannot establish new code at the growing end of the turn. It
        // may even contain the accepted paragraph and its continuation.
        let aligned = zip(previous, current).prefix { $0.prose.utf16.elementsEqual($1.prose.utf16) }.count
        // A held scan may be the only one to expose a new code role.
        // Match its occurrence in the entire source, including prose.
        // Region numbers and line breaks can both change on recovery.
        let common = zip(accepted.text.utf16, fresh.text.utf16).prefix(while: ==).count
        for line in fresh.lines {
            if line.region <= aligned, previous.indices.contains(line.region), !previous[line.region].prose.isEmpty {
                continue
            }
            if NSMaxRange(line.range) <= common && accepted.isMarked(line.range) { continue }
            if let mark = fresh.occurrence(of: line.range), !accepted.covers(mark) {
                provisionalCode.insert(mark)
            }
        }
        // Unclosed content can disappear before its role returns. Keep
        // these positions until a future accepted capture covers them.
        for line in accepted.lines where previous[line.region].prose.isEmpty {
            if NSMaxRange(line.range) <= common && fresh.isMarked(line.range) { continue }
            if let mark = accepted.occurrence(of: line.range), !fresh.covers(mark) {
                provisionalCode.insert(mark)
            }
        }
        return (missing, pending)
    }
}

/// Normalized coordinates are private to coverage checks. Never return
/// these offsets to speech or geometry, which retain the original UTF-16.
private struct CodeCapture {
    private(set) var text = ""
    private(set) var lines = [(text: String, region: Int, range: NSRange)]()
    private var marked = IndexSet()

    init(_ sections: [Section]) {
        var offset = 0
        for (index, section) in sections.enumerated() {
            for line in section.code.significantLines {
                let range = NSRange(location: offset, length: line.utf16.count)
                lines.append((line, index, range))
                text += line
                offset += range.length
                marked.insert(integersIn: range.location..<offset)
            }
            let prose = section.prose.significantLines.joined()
            text += prose
            offset += prose.utf16.count
        }
    }

    private var extent: [NSRange] { [NSRange(location: 0, length: text.utf16.count)] }

    func isMarked(_ range: NSRange) -> Bool {
        marked.contains(integersIn: range.location..<NSMaxRange(range))
    }

    func occurrence(of range: NSRange) -> LiteralOccurrence? {
        LiteralOccurrence(range, in: text as NSString, searching: extent)
    }

    func covers(_ mark: LiteralOccurrence) -> Bool {
        guard let range = mark.range(in: text as NSString, searching: extent) else { return false }
        return isMarked(range)
    }
}

/// A rewrapped line may start immediately after the previous match or at
/// a new line. An arbitrary substring inside a different token is not proof
/// of coverage. Both the cursor and the line starts use normalized UTF-16.
private struct MarkedRegion {
    let text: String
    private var starts = IndexSet()
    private var cursor = 0

    init(_ lines: [String]) {
        text = lines.joined()
        var offset = 0
        for line in lines {
            starts.insert(offset)
            offset += line.utf16.count
        }
    }

    mutating func consume(_ line: String) -> Bool {
        let source = text as NSString
        var start = cursor
        while start < source.length {
            let rest = NSRange(location: start, length: source.length - start)
            let match = source.range(of: line, options: .literal, range: rest)
            guard match.location != NSNotFound else { return false }
            if match.location == cursor || starts.contains(match.location) {
                cursor = NSMaxRange(match)
                return true
            }
            guard let next = starts.integerGreaterThan(match.location) else { break }
            start = next
        }
        return false
    }
}

private struct TableObservation {
    private(set) var layout: TableLayout
    let trailing: Bool
    private var anchor: LiteralOccurrence
    private let proseOffset: Int
    var extent: Int { anchor.literal.utf16.count }

    init?(_ table: TableLayout, in source: NSString, prose: IndexSet) {
        let ranges = prose.rangeView.map { NSRange($0) }
        guard let local = table.within(selection: table.range),
              let occurrence = LiteralOccurrence(table.range, in: source, searching: ranges) else { return nil }
        layout = local
        trailing = table.endsPassage(in: source)
        proseOffset = prose.count(in: 0..<table.range.location)
        anchor = occurrence
    }

    // Losing an earlier header role does not revoke the evidence that
    // newly appended cells belong to this table. Retain their positions
    // when the rows align, and always require the full observed extent.
    mutating func recordGrowth(_ local: TableLayout, at range: NSRange, in source: NSString, prose: [NSRange]) {
        if range.length > extent, let larger = LiteralOccurrence(range, in: source, searching: prose) {
            anchor = larger
            layout = layout.appendingCells(from: local)
        }
    }

    func occupies(_ table: TableLayout, in prose: IndexSet) -> Bool {
        prose.count(in: 0..<table.range.location) == proseOffset
    }

    func range(in source: NSString, prose: [NSRange]) -> NSRange? {
        anchor.range(in: source, searching: prose)
    }
}

/// The ordinal counts every possible start, including overlapping repeats.
/// Counting only marked occurrences would let a later marked copy stand
/// in for an earlier flattened one.
private struct LiteralOccurrence: Hashable {
    let literal: String
    private let ordinal: Int

    init?(_ range: NSRange, in source: NSString, searching ranges: [NSRange]) {
        literal = source.substring(with: range)
        guard let position = Self.find(literal, in: source, searching: ranges, where: { candidate, _ in candidate == range }) else { return nil }
        ordinal = position.index
    }

    func range(in source: NSString, searching ranges: [NSRange]) -> NSRange? {
        Self.find(literal, in: source, searching: ranges, where: { _, index in index == ordinal })?.range
    }

    private static func find(_ literal: String, in source: NSString, searching ranges: [NSRange],
                             where matches: (NSRange, Int) -> Bool) -> (range: NSRange, index: Int)? {
        var index = 0
        for range in ranges {
            var start = range.location
            while start < NSMaxRange(range) {
                let search = NSRange(location: start, length: NSMaxRange(range) - start)
                let match = source.range(of: literal, options: .literal, range: search)
                guard match.location != NSNotFound else { break }
                if matches(match, index) { return (match, index) }
                start = match.location + 1
                index += 1
            }
        }
        return nil
    }
}

private struct Section: Equatable {
    let code: String
    let prose: String
    let tables: [TableLayout] // Local to the untrimmed prose, including leading spaces.

    func hasTableRoles(in next: Section, trailing: Bool = false) -> Bool {
        tables.allSatisfy { old in
            let withheld = trailing && old == tables.last && old.endsPassage(in: prose as NSString)
            return next.tables.contains { $0.preservesCells(of: old, allowHeaderPromotion: withheld) }
        }
    }

    // A table can lose rows and its entire wrapper in the same scan.
    // Outside known table spans every UTF-16 unit must remain in order.
    // Inside, permit deletions only. A replacement value is still an edit.
    func containsTableFragment(_ next: Section) -> Bool {
        // Nested AX tables arrive innermost first and can share cells.
        // Only disjoint spans of the original prose can be sliced here.
        var covered = IndexSet()
        for table in tables { covered.insert(integersIn: table.range.location..<NSMaxRange(table.range)) }
        let spans = Array(covered.rangeView)
        guard let first = spans.first else { return false }
        let before = Array(prose.utf16), after = Array(next.prose.utf16)
        guard after.starts(with: before[..<first.lowerBound]) else { return false }
        var offsets = IndexSet(integer: first.lowerBound)
        for (index, span) in spans.enumerated() {
            let start = span.lowerBound
            var end = span.upperBound
            let following = index + 1 < spans.count ? spans[index + 1].lowerBound : before.count
            // A missing block can take its paragraph separator with it.
            if end < following, before[end] == 10 { end += 1 }
            let required = before[end..<following]
            var matches = IndexSet()
            for offset in offsets {
                // All shorter prefixes of a subsequence are valid too.
                var limit = offset
                for unit in before[start..<end] where limit < after.count && unit == after[limit] {
                    limit += 1
                }
                if required.isEmpty && following == before.count {
                    // A trailing table may lose rows just as a new paragraph
                    // arrives. Only the cells through its outermost known
                    // boundary must come from the old table.
                    // Without the wrapper or known following prose, no
                    // boundary separates a changed cell from new prose.
                    // Hold a surviving fragment through a line break,
                    // while a replacement of the whole passage is an edit.
                    guard let tableEnd = next.tables.lazy.filter({ $0.range.location == offset })
                        .map({ NSMaxRange($0.range) }).max() else {
                        if limit == after.count || limit > offset && after[offset...limit].contains(10) { return true }
                        continue
                    }
                    if limit >= tableEnd { return true }
                    continue
                }
                for boundary in offset...limit where after[boundary...].starts(with: required) {
                    matches.insert(boundary + required.count)
                }
            }
            if matches.isEmpty { return false }
            offsets = matches
        }
        return true
    }

    // The following prose closes the gap only if it can be distinguished
    // from the missing code. A quotation can otherwise stand in for an
    // entire flattened line, releasing the rest of the block into speech.
    func ambiguousBoundary(in next: Section) -> Bool {
        guard !code.isEmpty, !prose.isEmpty, code != next.code,
              tables.isEmpty || !hasTableRoles(in: next) else { return false }
        // Only an uncovered occurrence can substitute for the quotation.
        // Match in order so an edit to one line leaves later intact
        // occurrences protected, without counting one marked copy twice.
        var region = MarkedRegion(next.code.significantLines)
        let uncovered = code.significantLines.filter { !region.consume($0) }.joined()
        guard !uncovered.isEmpty else { return false }
        // The entire accepted prose may occur again starting inside the
        // gap and ending inside the prose, even when it is much longer
        // than the exposed line. Exclude only the known final occurrence.
        let accepted = prose.significantLines.joined()
        let possibleStarts = uncovered + accepted
        return possibleStarts.dropLast().contains(accepted)
    }

    /// Exclude already accepted prose, which may quote the skipped
    /// source. Only new text can expose a previously protected line.
    func exposes(_ missing: [String], after start: Int, before following: String) -> Bool {
        guard !missing.isEmpty, start < prose.utf16.count else { return false }
        let added = String(decoding: prose.utf16.dropFirst(start), as: UTF16.self)
        let exposed = added.significantLines
        // A line can cross both edges of an unmarked interval. A toolbar
        // label can also intervene just before the exposed text. Permit
        // either neighbor to complete a match, but require that the match
        // use at least one character from the unmarked interval.
        let boundary = code.significantLines.joined()
        let next = following.significantLines.joined()
        let content = exposed.joined()
        return missing.contains { line in
            if content.contains(line) || exposed.contains(where: { line.contains($0) }) { return true }
            let tail = boundary.suffix(line.count - 1)
            var remaining = line[...]
            for start in tail.indices where line.hasPrefix(tail[start...]) {
                remaining = line.dropFirst(tail[start...].count)
                break
            }
            return (content + next.prefix(remaining.count - 1)).contains(remaining)
        }
    }
}

private extension String {
    // Whitespace can move across any wrapper boundary. Compare coverage
    // in the same units on both sides, without changing source offsets.
    var significantLines: [String] {
        split(whereSeparator: \.isNewline).compactMap { line in
            let content = line.filter { !$0.isWhitespace }
            return content.isEmpty ? nil : String(content)
        }
    }
}
