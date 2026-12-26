import Foundation
import ReaderCore

public enum ChatRole: String, Sendable {
    case assistant, user, selection
}

/// Ranges are UTF-16 offsets in `text`, including separators between paragraphs.
public struct ChatMessage: Identifiable, Hashable, Sendable {
    public let id: String
    public let role: ChatRole
    public let text: String
    public let codeRanges: [NSRange]
    public let tables: [TableLayout]

    // Keep only the original source coordinates, never AX objects or another
    // copy of the text. A new capture can change these without changing the
    // message a caller compares, puts in a set, or sends to speech.
    final class Origin: Sendable {
        let pane: ChatPane
        let runs: [Passage.Run]
        let links: IndexSet

        init(pane: ChatPane, runs: [Passage.Run], links: IndexSet? = nil) {
            self.pane = pane
            self.runs = runs
            self.links = links ?? runs.linkCoverage
        }
    }

    fileprivate(set) var origin: Origin?

    public init(id: String, role: ChatRole, text: String, codeRanges: [NSRange] = [],
                tables: [TableLayout] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.codeRanges = codeRanges
        self.tables = tables
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.role == rhs.role && lhs.text == rhs.text
            && lhs.codeRanges == rhs.codeRanges && lhs.tables == rhs.tables
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(role)
        hasher.combine(text)
        hasher.combine(codeRanges)
        hasher.combine(tables)
    }

    package var passage: ReaderCore.Passage {
        ReaderCore.Passage(id: id, text: text, code: codeRanges, tables: tables)
    }

    package func exposesSkippedRun(from previous: ChatMessage) -> Bool {
        SkippedRuns(previous).exposed(in: self)
    }

    /// With identical text, retain each independently verified replacement
    /// for the next partial capture. A missing role elsewhere cannot revoke
    /// that evidence or change what this message contributes to speech.
    package func renewingAnchors(from latest: ChatMessage) -> ChatMessage {
        guard let origin, let fresh = latest.origin, origin !== fresh, origin.runs != fresh.runs,
              text.utf16.elementsEqual(latest.text.utf16),
              let mapped = Passage(message: latest, runs: fresh.runs).geometry(for: self) else { return self }
        let valid = Set(mapped.runs)
        // Renew whole leaves only. Never transfer an identity remapped to
        // a different occurrence, or one shared by several live leaves.
        let replacements = fresh.runs.filter(valid.contains)
        guard !replacements.isEmpty else { return self }
        var anchors = replacements
        if replacements.count != fresh.runs.count {
            var retained = IndexSet(integersIn: 0..<text.utf16.count)
            for run in replacements { retained.remove(integersIn: run.range.location..<NSMaxRange(run.range)) }
            anchors += origin.runs.flatMap { $0.slices(in: retained) }
            anchors.sort { $0.range.location < $1.range.location }
        }
        var copy = self
        copy.origin = Origin(pane: origin.pane, runs: anchors, links: origin.links)
        return copy
    }

    /// Once the caller has validated the prose, move its anchors to the
    /// new source coordinates. Existing words keep their identity and role
    /// even when repeated labels trade places or a link loses its wrapper.
    /// Newly appended leaves use the current capture's own anchors.
    package func retainingOrigins(from previous: ChatMessage, skippingCode: Bool) -> ChatMessage? {
        guard let prior = previous.origin else { return self }
        guard let origin, origin.pane == prior.pane, id == previous.id, role == previous.role else { return nil }
        let old = prior.runs.filter { !skippingCode || !$0.isCode }
        var shifted = [Passage.Run]()
        var acceptedEnd = 0
        var links = IndexSet()
        // A paragraph separator can be synthetic in one capture and part
        // of a leaf in another. Shift by the verified prose ranges, not by
        // the number of characters that happen to be inside text leaves.
        let before = previous.passage.proseRanges(skippingCode: skippingCode)
        let after = passage.proseRanges(skippingCode: skippingCode)
        var remaining = old[...]
        for (original, current) in zip(before, after) {
            let start = original.location, shift = current.location - start
            let end = start + min(original.length, current.length)
            acceptedEnd = end + shift
            for part in prior.links.rangeView(of: start..<end) {
                links.insert(integersIn: (part.lowerBound + shift)..<(part.upperBound + shift))
            }
            while let run = remaining.first, run.range.location < NSMaxRange(original) {
                remaining.removeFirst()
                guard run.range.location >= start, NSMaxRange(run.range) <= end else { continue }
                var anchor = run
                anchor.range.location += shift
                shifted.append(anchor)
            }
        }

        // If a surviving ID moved onto another occurrence, keep the old
        // anchors for the entire accepted prefix. New speech still gets
        // its own anchors, even when it extends the last existing leaf.
        let latest = Dictionary(grouping: origin.runs, by: \.sourceID)
        let displaced = shifted.contains { run in
            guard let live = latest[run.sourceID]?.first else { return false }
            return run.displaced(by: live, in: text)
        }
        var anchors = origin.runs
        if displaced {
            anchors = shifted + origin.runs.compactMap { run -> Passage.Run? in
                if skippingCode && run.isCode { return run }
                guard NSMaxRange(run.range) > acceptedEnd else { return nil }
                let skip = max(0, acceptedEnd - run.range.location)
                var tail = run
                tail.range.location += skip
                tail.sourceStart += skip
                tail.range.length -= skip
                return tail
            }
            anchors.sort { $0.range.location < $1.range.location }
        }
        // Only the chosen anchors can add link roles. A displaced link
        // must not reserve the identical plain label it briefly occupied.
        links.formUnion(anchors.linkCoverage)
        var accepted = self
        accepted.origin = Origin(pane: origin.pane, runs: anchors, links: links)
        return accepted
    }
}

/// A code wrapper can vanish, even after its children have been replaced.
/// Remember positive evidence for the lifetime of one streaming turn.
/// The IDs convey no authority outside that turn and its pane.
package struct SkippedRuns {
    private let pane: ChatPane?
    private let id: String
    private let role: ChatRole
    private var sources = Set<String>()
    // A verified refresh can replace an accepted leaf ID. Its section
    // and relative UTF-16 range remain stable while the turn grows.
    private var disputedProse = [String: (section: Int, relative: Passage.Run)]()

    package init(_ message: ChatMessage) {
        pane = message.origin?.pane
        id = message.id
        role = message.role
        sources = Set(runs(in: message).lazy.filter(\.isCode).map(\.sourceID))
    }

    private func runs(in message: ChatMessage) -> [Passage.Run] {
        guard message.id == id, message.role == role, let origin = message.origin,
              origin.pane == pane else { return [] }
        return origin.runs
    }

    /// An expanding wrapper may absorb already accepted prose. That
    /// capture cannot be played. Still retain any genuinely new code in
    /// it, without teaching either evidence store to exclude the prose.
    package mutating func observe(_ message: ChatMessage, after accepted: ChatMessage)
        -> (passage: ReaderCore.Passage, incomplete: Bool) {
        let prior = runs(in: accepted), latest = runs(in: message)
        let before = accepted.text as NSString, after = message.text as NSString
        let oldIDs = Dictionary(grouping: prior, by: \.sourceID)
        let newIDs = Dictionary(grouping: latest, by: \.sourceID)
        let sections = accepted.passage.proseRanges(skippingCode: true)
        // Compare positions in accepted prose only. Neither synthetic
        // separators nor the length of skipped code is stable across
        // wrapper changes. A disputed leaf still occupies its prose slot
        // until its position and role can be verified on restoration.
        var remaining = prior.filter { !$0.isCode }[...]
        var offset = 0
        var conflicts = IndexSet()
        for run in latest {
            guard run.isCode else {
                offset += run.range.length
                continue
            }
            while let first = remaining.first, first.range.length <= offset {
                offset -= first.range.length
                remaining.removeFirst()
            }
            var original = oldIDs[run.sourceID]?.first(where: { !$0.isCode })
            if oldIDs[run.sourceID] == nil, !sources.contains(run.sourceID),
               let candidate = remaining.first,
               newIDs[candidate.sourceID]?.contains(where: { !$0.isCode }) != true,
               candidate.sharesPrefix(in: before, startingAt: offset, with: run, in: after) {
                original = candidate
            }
            if var anchor = original, oldIDs[anchor.sourceID]?.count == 1,
               let index = sections.firstIndex(where: { NSIntersectionRange(anchor.range, $0) == anchor.range }) {
                // A contradictory role does not revoke a trusted identity,
                // even if the wrapper also truncated or extended its text.
                anchor.range.location -= sections[index].location
                disputedProse[run.sourceID] = (index, anchor)
            } else {
                sources.insert(run.sourceID)
                disputedProse.removeValue(forKey: run.sourceID)
                continue
            }
            offset += run.range.length
            conflicts.insert(integersIn: run.range.location..<NSMaxRange(run.range))
        }
        if conflicts.isEmpty {
            // Only a unique restoration at the accepted prose position
            // resolves a conflict. The spoken prefix is checked separately.
            if !disputedProse.isEmpty {
                let newRanges = message.passage.proseRanges(skippingCode: true)
                for run in latest {
                    guard let slot = disputedProse[run.sourceID] else { continue }
                    guard newIDs[run.sourceID]?.count == 1, sections.indices.contains(slot.section),
                          newRanges.indices.contains(slot.section),
                          slot.relative.restored(by: run, among: latest, from: sections[slot.section],
                                                 to: newRanges[slot.section], before: before, after: after)
                    else { return (message.passage, true) }
                    disputedProse.removeValue(forKey: run.sourceID)
                }
            }
            return (message.passage, exposed(in: message))
        }
        let code = message.codeRanges.flatMap { range -> [NSRange] in
            var covered = IndexSet(integersIn: range.location..<NSMaxRange(range))
            covered.subtract(conflicts)
            return covered.rangeView.map { NSRange($0) }
        }
        return (ReaderCore.Passage(id: id, text: message.text, code: code, tables: message.tables), true)
    }

    package func exposed(in message: ChatMessage) -> Bool {
        guard !sources.isEmpty else { return false }
        let source = message.text as NSString
        return runs(in: message).contains { run in
            !run.isCode && sources.contains(run.sourceID)
                && source.rangeOfCharacter(from: .whitespacesAndNewlines.inverted,
                                           options: [], range: run.range).location != NSNotFound
        }
    }
}

private extension Passage.Run {
    /// Validate the accepted span across all adjacent leaves. The disputed
    /// identity can survive on either side of an inline style split.
    func restored(by run: Self, among latest: [Self], from previous: NSRange, to section: NSRange,
                  before: NSString, after: NSString) -> Bool {
        guard NSMaxRange(range) <= min(previous.length, section.length) else { return false }
        let original = NSRange(location: previous.location + range.location, length: range.length)
        var projected = self
        projected.range.location += section.location
        let span = projected.range
        guard !projected.displaced(by: run, in: after as String),
              before.substring(with: original).utf16.elementsEqual(after.substring(with: span).utf16) else { return false }
        var end = span.location
        for piece in latest where NSMaxRange(piece.range) > end {
            guard piece.range.location <= end, sameRole(as: piece) else { return false }
            end = NSMaxRange(piece.range)
            if end >= NSMaxRange(span) { return true }
        }
        return false
    }
}

public struct ChatSnapshot: Sendable {
    public let messages: [ChatMessage]
    public let selection: ChatMessage?
    public let isStreaming: Bool

    /// Only hosts with a stable, process-scoped conversation key supply this.
    /// Other snapshots establish continuity through their shared message IDs.
    package let sessionID: String?
    /// The composer can still show Stop when the generating reply is unmounted.
    package let sessionIsGenerating: Bool

    public init(messages: [ChatMessage], selection: ChatMessage?, isStreaming: Bool,
                sessionID: String? = nil, sessionIsGenerating: Bool? = nil) {
        self.sessionID = sessionID
        self.sessionIsGenerating = sessionIsGenerating ?? isStreaming
        self.messages = messages
        self.selection = selection
        self.isStreaming = isStreaming
    }
}

/// A projection of the accessibility tree. No AppKit objects cross the reader actor boundary.
struct Node: Sendable {
    let id: String
    let role: String
    var subrole = ""
    var classes: Set<String> = []
    var text = ""
    var children: [Node] = []
    var columnHeaders: Set<String> = []
    var identifier = ""
    var startsParagraph = false
    var unloadedCode = false
    var inlineLinks: [NSRange] = []

    var isEditor: Bool {
        ["AXTextArea", "AXTextField", "AXComboBox"].contains(role) || subrole == "AXSecureTextField"
    }

    /// Inline file mentions and ordinary Markdown links use different
    /// buttons. Both own clicks, but their visible labels belong in speech.
    var isLink: Bool {
        if role == "AXLink" { return true }
        if (role == "AXButton" || role == "AXPopUpButton") && classes.contains("chat-markdown-file-link") { return true }
        guard role == "AXButton" else { return false }
        if classes.isSuperset(of: ["inline-pill", "text-link"]) { return true }
        return classes.contains {
            $0 == "text-link-primary" || $0.hasPrefix("InlineMentionFocusRing-")
        }
    }

    /// Hermes wraps editable user prompts in a button whose accessible label is
    /// "Edit message". Descend into its visible text leaves (or read its text
    /// marker range when flattened) without ever using AXTitle.
    var isUserBubbleControl: Bool {
        role == "AXButton" && classes.contains("composer-human-message")
            && !classes.contains("ui-prompt-input__container")
    }

    /// Prefer the original text leaves when a link or user bubble button exposes its children.
    func suppliesText(hasChildren: Bool) -> Bool {
        role == "AXStaticText" || (isLink || isUserBubbleControl) && !hasChildren
    }

    /// The attachment placeholder can accompany a file caption or stand alone.
    static func visibleLinkLabel(_ markerText: String) -> String? {
        let label = markerText.replacingOccurrences(of: "\u{fffc}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? nil : label
    }

    var isControl: Bool {
        ["AXButton", "AXPopUpButton", "AXCheckBox", "AXMenuButton", "AXToolbar", "AXImage",
         "AXSlider", "AXRadioButton", "AXMenu", "AXSplitter", "AXScrollBar"].contains(role)
    }

    var excluded: Bool {
        isEditor || role == "AXColumn" || classes.contains { $0.hasPrefix("ActionBar-") }
            || ["AXLandmarkComplementary", "AXLandmarkNavigation", "AXApplicationStatus",
                     "AXTabPanel", "AXLandmarkBanner"].contains(subrole)
            || classes.contains("text-tertiary") && classes.contains("text-xs")
            || classes == ["outline-none"]
            || !classes.isDisjoint(with: ["group/activity-header", "group/resource-card",
                                           "group/turn-diff-header", "group/tool-call"])
    }

    var isFooter: Bool { classes.contains { $0.hasPrefix("footer-") } }

    private var isUserBubble: Bool { classes.contains("bg-user-message") || classes.contains("text-user-message") }

    /// The desktop web view flattens turns into sibling headings and content blocks.
    /// The heading's identity survives replacements of its streaming paragraph nodes.
    func speaker(next: Node?) -> ChatRole? {
        guard !text.isEmpty, role == "AXHeading" || role == "AXGroup" || classes.contains("sr-only") else {
            return nil
        }
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if role == "AXGroup" {
            switch label {
            case "you", "you said:", "you:": return .user
            case "chatgpt", "chatgpt said:", "chatgpt:": return .assistant
            default: return nil
            }
        }
        guard role == "AXHeading" || role == "AXStaticText" else { return nil }
        if role == "AXHeading", classes.contains("sr-only") {
            if next?.isUserBubble == true { return .user }
            if label.contains("chatgpt") { return .assistant }
        }
        guard role == "AXHeading" && classes.isEmpty || classes.contains("sr-only") else { return nil }
        switch label {
        case "you said:", "you said", "you:": return .user
        case "chatgpt said:", "chatgpt said", "chatgpt:": return .assistant
        default: return nil
        }
    }

    var isCodeBlock: Bool {
        classes.contains { name in
            let lower = name.lowercased()
            return lower.hasPrefix("codeblock") || lower.hasPrefix("code-block") || lower.hasPrefix("codecontent-")
                || lower == "epitaxy-codeblock" || lower == "epitaxy-fence"
                || lower == "hljs" || lower == "md-code-block" || lower == "md-pre"
                || lower == "cm-content" || lower.hasPrefix("pre-")
                || lower == "group/code" || lower == "aui-shiki" || lower == "shiki"
        } || classes.isSuperset(of: ["font-mono", "whitespace-pre-wrap", "leading-snug"])
          || subrole == "AXCodeStyleGroup" && (text.contains("\n") || children.contains { $0.text.contains("\n") })
    }

    // Offscreen, ChatGPT can drop the ActionBar group and expose its
    // language label directly before the controls and code body. Never
    // infer a label from the text itself or from an unstructured block.
    var hasFlattenedCodeLabel: Bool {
        guard role == "AXGroup", children.first?.role == "AXStaticText",
              classes.contains(where: { $0.hasPrefix("CodeBlock-") }),
              let body = children.dropFirst().first(where: { !$0.isControl || $0.isLink }) else { return false }
        return body.role == "AXGroup" && body.classes.contains { $0.hasPrefix("CodeContent-") }
    }

    var isParagraph: Bool {
        role == "AXHeading" || role == "AXCell" || role == "AXListItem" || isCodeBlock
            || classes.isSuperset(of: ["wrap-anywhere", "leading-(--dt-line-height)"])
                && !classes.contains("aui-md") && !classes.contains("text-pretty")
            || classes.isSuperset(of: ["whitespace-pre-line", "block"])
            || classes.contains {
                $0.hasPrefix("Paragraph-") || $0.hasPrefix("ListItem-") || $0 == "cm-line" || $0 == "whitespace-pre-wrap" && subrole != "AXCodeStyleGroup"
            }
    }
}

struct Passage {
    struct Run: Hashable, Sendable {
        let sourceID: String
        var range: NSRange
        var sourceStart: Int
        let previousID: String?
        let isCode: Bool
        let isLink: Bool
        var isTableCell = false
        // A list item can start with another list. Both markers precede
        // the first spoken leaf, in outer-to-inner order.
        var listMarkers: [String] = []
        // Native links within a single leaf, always in source coordinates.
        var inlineLinks: [NSRange] = []

        func messageOffset(for local: Int) -> Int {
            local - sourceStart + range.location
        }

        func localRange(for requested: NSRange) -> NSRange? {
            let overlap = NSIntersectionRange(range, requested)
            guard overlap.length > 0 else { return nil }
            return NSRange(location: overlap.location - range.location + sourceStart, length: overlap.length)
        }
    }
    let message: ChatMessage
    let runs: [Run]

    init(message: ChatMessage, runs: [Run], in pane: ChatPane? = nil) {
        var message = message
        if let pane { message.origin = .init(pane: pane, runs: runs) }
        self.message = message
        self.runs = runs
    }

    /// Streaming may extend the captured text, but a replaced chat, edited
    /// prefix or retokenized Unicode cannot safely use the old offsets.
    func contains(_ earlier: ChatMessage) -> Bool {
        if let origin = earlier.origin {
            guard origin.pane == message.origin?.pane else { return false }
            if origin === message.origin { return true }
        }
        return message.id == earlier.id && message.role == earlier.role
            && message.text.utf16.starts(with: earlier.text.utf16)
    }

    /// Use the original message offsets even when Chromium returns different
    /// separators for selected text that crosses inline styles or paragraphs.
    func selected(_ selectionText: String) -> Passage? {
        // A selection across file buttons can include their icon markers.
        // The transcript contains only the captions.
        let value = selectionText.contains("\u{fffc}") && runs.contains(where: \.isLink)
            ? selectionText.replacingOccurrences(of: "\u{fffc}", with: "") : selectionText
        guard !value.isEmpty else { return nil }
        let source = message.text as NSString
        let literal = source.range(of: value, options: .literal)
        let list = literal.location == NSNotFound ? selectedListRange(value, in: source) : nil
        var match = list?.range ?? literal
        if match.location == NSNotFound {
            let words = value.split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty, words.count < 4096 else { return nil }
            let pattern = words.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s*"#)
            match = source.range(of: pattern, options: .regularExpression)
        }
        guard match.location != NSNotFound, match.length > 0 else { return nil }
        let repeated = list?.repeated ?? (source.range(of: source.substring(with: match), options: [.literal, .backwards]) != match)
        return selected(range: match, repeated: repeated)
    }

    func selected(range match: NSRange, repeated: Bool = false) -> Passage? {
        guard match.length > 0, Range(match, in: message.text) != nil else { return nil }
        let source = message.text as NSString
        func overlap(_ range: NSRange) -> NSRange? {
            let common = NSIntersectionRange(match, range)
            guard common.length > 0 else { return nil }
            return NSRange(location: common.location - match.location, length: common.length)
        }

        let selection = ChatMessage(id: "\(message.id):selection:\(match.location):\(match.length)",
                                    role: .selection, text: source.substring(with: match),
                                    codeRanges: message.codeRanges.compactMap(overlap),
                                    tables: message.tables.compactMap { $0.within(selection: match) })
        let fragments: [Run] = runs.compactMap { run in
            guard let selected = overlap(run.range) else { return nil }
            return Run(sourceID: run.sourceID, range: selected,
                       sourceStart: run.sourceStart + match.location + selected.location - run.range.location,
                       previousID: run.previousID, isCode: run.isCode, isLink: run.isLink,
                       isTableCell: run.isTableCell, inlineLinks: run.inlineLinks)
        }
        return Passage(message: selection, runs: repeated ? [] : fragments, in: message.origin?.pane)
    }

    /// Chromium's AXStringForTextMarkerRange concatenates leaves without
    /// paragraph separators, including nonspoken markers like "• " or "1. ".
    /// Only accept a match spanning a real marker in the captured list.
    private func selectedListRange(_ value: String, in source: NSString) -> (range: NSRange, repeated: Bool)? {
        guard runs.contains(where: { !$0.listMarkers.isEmpty }) else { return nil }
        let native = NSMutableString(capacity: source.length)
        var markers: [NSRange] = []
        let locations = runs.map { run in
            for marker in run.listMarkers {
                markers.append(NSRange(location: native.length, length: marker.utf16.count))
                native.append(marker)
            }
            let start = native.length
            native.append(source.substring(with: run.range))
            return start
        }
        // "1. Repeat" can also occur inside "11. Repeat". Count only
        // matches that include the entire first marker they touch.
        var remaining = markers[...]
        var match: NSRange?
        var repeated = false
        var start = 0
        while start < native.length {
            let search = NSRange(location: start, length: native.length - start)
            let candidate = native.range(of: value, options: .literal, range: search)
            guard candidate.location != NSNotFound else { break }
            remaining = remaining.drop(while: { NSMaxRange($0) <= candidate.location })
            guard let marker = remaining.first else { break }
            if candidate.location <= marker.location, NSMaxRange(candidate) >= NSMaxRange(marker) {
                if match != nil { repeated = true; break }
                match = candidate
            }
            start = candidate.location + 1
        }
        guard let match else { return nil }
        var selected: NSRange?
        for (start, run) in zip(locations, runs) {
            let overlap = NSIntersectionRange(match, NSRange(location: start, length: run.range.length))
            guard overlap.length > 0 else { continue }
            let range = NSRange(location: run.range.location + overlap.location - start, length: overlap.length)
            selected = selected.map { NSUnionRange($0, range) } ?? range
        }
        guard let selected else { return nil }
        return (selected, repeated)
    }
}

struct Transcript {
    private let pane: ChatPane
    private(set) var passages: [Passage] = []
    private(set) var isStreaming = false

    private struct Turn {
        let id: String
        let role: ChatRole
        var text = ""
        var blocks: [NSRange] = []
        var tables: [TableLayout] = []
        var runs: [Passage.Run] = []
        var lastParagraph: String?
        var lastCodeBlock: String?

        /// A virtualized fence still separates two prose sections. Reserve
        /// one silent UTF-16 unit for Stop and Skip, with no AX glyph target.
        mutating func reserveCodeBoundary() {
            // Match append's prose prefix when the fence loads mid-stream.
            if !text.isEmpty { text += "\n" }
            blocks.append(NSRange(location: text.utf16.count, length: 1))
            text += "\n"
            lastParagraph = nil
            lastCodeBlock = nil
        }

        mutating func append(_ node: Node, paragraph: String, codeBlock: String?, link: Bool) {
            guard !node.text.isEmpty else { return }
            let sameLine = paragraph == lastParagraph
            if !sameLine && !text.isEmpty { text += "\n" }
            let range = NSRange(location: text.utf16.count, length: node.text.utf16.count)
            runs.append(.init(sourceID: node.id, range: range, sourceStart: 0,
                              previousID: sameLine ? runs.last?.sourceID : nil, isCode: codeBlock != nil,
                              isLink: link, inlineLinks: node.inlineLinks))
            if let codeBlock {
                // Group the lines of one block, never two adjacent blocks.
                if lastCodeBlock == codeBlock, let previous = blocks.last {
                    blocks[blocks.count - 1] = NSUnionRange(previous, range)
                } else {
                    blocks.append(range)
                }
            }
            text += node.text
            lastParagraph = paragraph
            lastCodeBlock = codeBlock
        }
    }

    private var turn: Turn?

    init(_ root: Node, pane: ChatPane = .main) {
        self.pane = pane
        visit(root)
        finish()
    }

    /// Hosts with explicit turn boundaries can reuse the same source
    /// mapping, table processing, list markers and code handling.
    struct Blocks {
        let id: String
        let role: ChatRole
        var content: [Node] = []
        // Some hosts turn the whole prompt into an Edit control.
        var ownsClicks = false
    }

    init(turns: [Blocks], streaming: Bool, pane: ChatPane = .main, excluding: (Node) -> Bool = { _ in false }) {
        self.pane = pane
        for blocks in turns {
            turn = Turn(id: blocks.id, role: blocks.role)
            for block in blocks.content {
                visit(block, paragraph: block.id, codeBlock: block.subrole == "AXCodeStyleGroup" ? block.id : nil,
                      inLink: blocks.ownsClicks, excluding: excluding)
            }
            finish()
        }
        isStreaming = streaming && passages.last?.message.id == turns.last?.id && turns.last?.role == .assistant
    }

    private mutating func finish() {
        defer { turn = nil }
        guard let turn, !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || turn.runs.isEmpty && !turn.blocks.isEmpty else { return }
        let message = ChatMessage(id: turn.id, role: turn.role, text: turn.text, codeRanges: turn.blocks,
                                  tables: turn.tables)
        passages.append(Passage(message: message, runs: turn.runs, in: pane))
    }

    private mutating func visit(_ node: Node, paragraph: String? = nil, codeBlock: String? = nil,
                                inFooter: Bool = false, inLink: Bool = false,
                                excluding: (Node) -> Bool = { _ in false }) {
        guard !node.excluded, !excluding(node) else { return }
        if node.unloadedCode { turn?.reserveCodeBoundary(); return }
        if node.suppliesText(hasChildren: !node.children.isEmpty) {
            if !inFooter {
                turn?.append(node, paragraph: node.startsParagraph ? node.id : paragraph ?? node.id, codeBlock: codeBlock,
                             link: inLink || node.isLink || node.isUserBubbleControl)
            }
            return
        }
        if node.isControl && !node.isLink && !node.isUserBubbleControl {
            let label = node.text.lowercased()
            if ["stop generating", "stop streaming", "stop response"].contains(label) || inFooter && label == "stop" {
                isStreaming = true
            }
            return
        }
        let block = node.isParagraph ? node.id : paragraph
        let startsCode = node.isCodeBlock || node.subrole == "AXCodeStyleGroup" && paragraph == nil
        let enclosingCode = codeBlock ?? (startsCode ? node.id : nil)
        if node.role == "AXTable" {
            // Chromium exposes the same cells as rows, columns and headers.
            let rows = node.children.filter { $0.role == "AXRow" }
            if !rows.isEmpty {
                visitTable(rows, headerIDs: node.columnHeaders, codeBlock: enclosingCode, inFooter: inFooter,
                           excluding: excluding)
                return
            }
        }
        var marker: (text: String, runIndex: Int)?
        for (index, child) in node.children.enumerated() {
            if index == 0 && node.hasFlattenedCodeLabel { continue }
            if child.role == "AXListMarker" {
                if let index = turn?.runs.count { marker = (child.text, index) }
                continue
            }
            let next = index + 1 < node.children.count ? node.children[index + 1] : nil
            // Chromium presents items as AXGroup. Inline styles within an
            // item share its line, while a nested list starts its own items.
            let paragraphID = node.role == "AXList" ? child.id : block
            if paragraphID == nil, let role = child.speaker(next: next), !inFooter {
                finish()
                turn = Turn(id: child.id, role: role)
                if child.role == "AXGroup" {
                    visit(child, excluding: excluding)
                    finish()
                }
            } else if !child.classes.contains("sr-only") {
                visit(child, paragraph: paragraphID, codeBlock: enclosingCode, inFooter: inFooter || node.isFooter,
                      inLink: inLink || node.isLink || node.isUserBubbleControl, excluding: excluding)
            }
        }
        // Empty items must not donate their marker to the following paragraph.
        if let marker, !marker.text.isEmpty, let count = turn?.runs.count, marker.runIndex < count {
            turn?.runs[marker.runIndex].listMarkers.insert(marker.text, at: 0)
        }
    }

    /// Capture ranges as each cell enters the original message. Leave the text
    /// and runs unchanged so selection and hit-testing use the same offsets
    /// regardless of the table options chosen for a later playback.
    private mutating func visitTable(_ rows: [Node], headerIDs: Set<String>, codeBlock: String?, inFooter: Bool,
                                     excluding: (Node) -> Bool = { _ in false }) {
        guard !inFooter, turn != nil else { return }
        guard rows.allSatisfy({ row in row.children.allSatisfy { $0.role == "AXCell" } }) else {
            // Unfamiliar layouts can still be read literally.
            for row in rows { visit(row, codeBlock: codeBlock, excluding: excluding) }
            return
        }
        var headers = [NSRange?]()
        var data = [[NSRange?]]()
        for (index, row) in rows.enumerated() {
            var cells = [NSRange?]()
            for cell in row.children {
                let start = turn?.runs.count ?? 0
                visit(cell, codeBlock: codeBlock, excluding: excluding)
                guard let count = turn?.runs.count, start < count,
                      let first = turn?.runs[start], let last = turn?.runs.last else {
                    cells.append(nil)
                    continue
                }
                for index in start..<count { turn?.runs[index].isTableCell = true }
                cells.append(NSUnionRange(first.range, last.range))
            }
            if index == 0 && row.children.allSatisfy({ cell in
                headerIDs.contains(cell.id) || cell.classes.contains { $0.hasPrefix("TableHeaderCell-") }
            }) {
                headers = cells
            } else {
                data.append(cells)
            }
        }
        if let layout = TableLayout(headers: headers, rows: data) {
            turn?.tables.append(layout)
        }
    }
}
