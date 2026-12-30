import Foundation

extension Passage {
    /// Keep a reading's offsets on both sides of the geometry API. A complete
    /// prefix can use fresh layout directly, even if the host rebuilt its nodes.
    /// Otherwise only the leaves we can identify independently survive.
    func geometry(for accepted: ChatMessage) -> Passage? {
        let prefix = contains(accepted)
        guard let original = accepted.origin else { return prefix ? limited(to: accepted) : nil }
        guard message.id == accepted.id, message.role == accepted.role,
              original.pane == message.origin?.pane else { return nil }
        if original === message.origin, Set(runs.lazy.map(\.sourceID)).count == runs.count { return self }

        guard accepted.role != .selection else { return nil }
        // A newly accepted suffix can share a leaf with a displaced word.
        // Its local start names a separate slice, never another occurrence
        // of the original whole leaf.
        let originals = original.runs.filter { $0.sourceStart == 0 }
        let prior = Dictionary(grouping: originals, by: \.sourceID)
        let latest = Dictionary(grouping: runs, by: \.sourceID)

        // Inline styles can split or merge while the text stays identical.
        // Compare roles in message coordinates. A surviving identity that
        // moved to a different occurrence must be resolved locally instead.
        let complete = accepted.text.utf16.count == message.text.utf16.count
        if prefix, let current = message.origin, prior.count == originals.count,
           latest.count == runs.count, originals.allSatisfy({ old in
               guard let live = latest[old.sourceID]?.first else { return complete }
               return !old.displaced(by: live, in: message.text)
           }) {
            var uncertain = original.links.symmetricDifference(current.links)
            for role in [\Run.isCode, \Run.isTableCell] {
                uncertain.formUnion(original.runs.coverage(of: role).symmetricDifference(runs.coverage(of: role)))
            }
            return limited(to: accepted, excluding: uncertain)
        }

        let before = accepted.text as NSString
        let after = message.text as NSString
        let mapped = original.runs.compactMap { old -> (run: Run, shift: Int)? in
            guard (prior[old.sourceID]?.count ?? 0) <= 1, let matches = latest[old.sourceID], matches.count == 1,
                  var live = matches.first, live.sameRole(as: old),
                  live.range.length == old.range.length + old.sourceStart else { return nil }
            live.range.location += old.sourceStart
            live.range.length = old.range.length
            live.sourceStart = old.sourceStart
            guard after.substring(with: live.range).utf16.elementsEqual(before.substring(with: old.range).utf16)
            else { return nil }
            // Wrapping and inline neighbors belong to the current layout.
            let shift = live.range.location - old.range.location
            live.range = old.range
            return (live, shift)
        }
        var uncertain = original.links
        uncertain.subtract(mapped.map(\.run).linkCoverage)
        // A moved leaf and a newly accepted suffix can refer to the
        // same live glyph. Reserve neither occurrence until there is
        // one inverse seek offset for every displayed character.
        var occupied = IndexSet(), overlaps = IndexSet()
        for (run, shift) in mapped {
            let live = (run.range.location + shift)..<(NSMaxRange(run.range) + shift)
            for part in occupied.rangeView(of: live) { overlaps.insert(integersIn: part) }
            occupied.insert(integersIn: live)
        }
        if !overlaps.isEmpty {
            for (run, shift) in mapped {
                let live = (run.range.location + shift)..<(NSMaxRange(run.range) + shift)
                for part in overlaps.rangeView(of: live) {
                    uncertain.insert(integersIn: (part.lowerBound - shift)..<(part.upperBound - shift))
                }
            }
        }
        return Passage(message: accepted, runs: wholeWords(in: accepted.text, mapped: mapped, excluding: uncertain))
    }

    // A styled word must be covered without gaps in both texts. Its pieces
    // must all shift by the same amount and still span a whole live word.
    private func wholeWords(in text: String, mapped: [(run: Run, shift: Int)], excluding: IndexSet) -> [Run] {
        let liveWords = Set(message.text.ranges(of: /\S+/).map { NSRange($0, in: message.text) })
        var covered = IndexSet()
        for (run, _) in mapped { covered.insert(integersIn: run.range.location..<NSMaxRange(run.range)) }
        covered.subtract(excluding)
        var remaining = mapped[...]
        for word in text.ranges(of: /\S+/) {
            let span = NSRange(word, in: text)
            let indices = span.location..<NSMaxRange(span)
            remaining = remaining.drop(while: { NSMaxRange($0.run.range) <= span.location })
            guard let first = remaining.first else { break }
            let pieces = remaining.prefix(while: { $0.run.range.location < NSMaxRange(span) })
            if !covered.contains(integersIn: indices) || !pieces.allSatisfy({ $0.shift == first.shift })
                || !liveWords.contains(NSRange(location: span.location + first.shift, length: span.length)) {
                covered.remove(integersIn: indices)
            }
        }
        // A lost role can leave a hole in the middle of a merged leaf.
        return mapped.flatMap { $0.run.slices(in: covered) }
    }

    private func limited(to accepted: ChatMessage, excluding: IndexSet = []) -> Passage {
        let length = accepted.text.utf16.count
        if excluding.isEmpty, length == message.text.utf16.count { return Passage(message: accepted, runs: runs) }
        var prefix = Array(runs.prefix { $0.range.location < length })
        if let last = prefix.last, NSMaxRange(last.range) > length {
            prefix[prefix.count - 1].range.length = length - last.range.location
        }
        // An appended suffix can continue the final word across several styles.
        return Passage(message: accepted, runs: wholeWords(in: accepted.text, mapped: prefix.map { ($0, 0) }, excluding: excluding))
    }
}

extension Passage.Run {
    /// Both positions are in the same validated text. A style split
    /// can move one end of a leaf. Equal text at two different starts
    /// is ambiguous even if the two occurrences overlap.
    func displaced(by live: Self, in text: String) -> Bool {
        guard range.location != live.range.location else { return false }
        guard NSIntersectionRange(range, live.range).length > 0 else { return true }
        return sharesPrefix(in: text as NSString, with: live, in: text as NSString)
    }

    func sharesPrefix(in before: NSString, startingAt offset: Int = 0, with live: Self, in after: NSString) -> Bool {
        let length = min(range.length - offset, live.range.length)
        let old = before.substring(with: NSRange(location: range.location + offset, length: length))
        let new = after.substring(with: NSRange(location: live.range.location, length: length))
        return old.utf16.elementsEqual(new.utf16)
    }

    func slices(in included: IndexSet) -> [Self] {
        included.rangeView(of: range.location..<NSMaxRange(range)).map { part in
            var trimmed = self
            trimmed.sourceStart += part.lowerBound - range.location
            trimmed.range = NSRange(part)
            return trimmed
        }
    }

    func sameRole(as other: Self) -> Bool {
        isCode == other.isCode && isLink == other.isLink && isTableCell == other.isTableCell
    }
}

extension Array where Element == Passage.Run {
    /// Remember native links even if a later capture exposes just the
    /// paragraph value. A selection or a remapped tail may start mid-leaf.
    var linkCoverage: IndexSet {
        var result = coverage(of: \.isLink)
        for run in self where !run.inlineLinks.isEmpty {
            let local = NSRange(location: run.sourceStart, length: run.range.length)
            for link in run.inlineLinks {
                let part = NSIntersectionRange(link, local)
                guard part.length > 0 else { continue }
                let start = run.messageOffset(for: part.location)
                result.insert(integersIn: start..<(start + part.length))
            }
        }
        return result
    }

    func coverage(of role: KeyPath<Element, Bool>) -> IndexSet {
        var result = IndexSet()
        for run in self where run[keyPath: role] {
            result.insert(integersIn: run.range.location..<NSMaxRange(run.range))
        }
        return result
    }
}
