import AppKit
import ApplicationServices

public enum ChatAccessError: LocalizedError {
    case permission, notRunning, noWindow, busy

    public var errorDescription: String? {
        switch self {
        case .permission: "Allow Accessibility access to read messages."
        case .notRunning: "Open a conversation in a supported desktop app."
        case .noWindow: "Open a conversation in the active chat window."
        case .busy: "The chat app isn’t responding. Try again in a moment."
        }
    }
}

/// A slow tree walk must not hold up the reader's live geometry queries.
/// Only completed captures cross executors, with a single owner at a time.
private struct Scan {
    let capture: Capture
    let transcript: Transcript
    var selection: Passage?
    var t3ReplyCompleted: Bool?
}

private actor Discovery {
    private var xcodeReplies = [ChatPane: [Transcript.Blocks]]()

    func scan(_ target: ChatTarget, includeSelection: Bool) throws
        -> sending (panes: [ChatPane: Scan], focused: ChatPane?) {
        guard ChatReader.isTrusted else { throw ChatAccessError.permission }
        guard ChatTarget(NSRunningApplication(processIdentifier: target.pid)) == target else {
            throw ChatAccessError.notRunning
        }
        let next = try Capture(target: target)
        var panes = try next.discover(xcodeReplies: &xcodeReplies)
        let focused = next.focusedPane(in: panes)
        if includeSelection {
            let checkBounds = panes.count > 1
            for (id, scan) in panes {
                panes[id]?.selection = scan.capture.selection(in: scan.transcript, checkBounds: checkBounds)
            }
        }
        return (panes, focused)
    }
}

public actor ChatReader {
    public nonisolated let target: ChatTarget
    public nonisolated static var isTrusted: Bool { AXIsProcessTrusted() }

    private let discovery = Discovery()
    private var panes: [ChatPane: PaneReader] = [:]

    public init(target: ChatTarget) { self.target = target }

    public func snapshot(includeSelection: Bool = true) async throws -> ChatWindowSnapshot {
        let window = try await discovery.scan(target, includeSelection: includeSelection)
        try Task.checkCancellation()
        var snapshots: [ChatPane: ChatSnapshot] = [:]
        panes = panes.filter { window.panes[$0.key] != nil }
        for (id, scan) in window.panes {
            let pane = panes[id] ?? PaneReader()
            panes[id] = pane
            snapshots[id] = pane.apply(scan)
        }
        return ChatWindowSnapshot(panes: snapshots, focused: window.focused)
    }

    public func viewport(in pane: ChatPane = .main) -> CGRect? { panes[pane]?.viewport() }

    public func anchors(for messages: [ChatMessage], in pane: ChatPane = .main) -> [String: CGRect] {
        layout(for: messages, spoken: nil, in: pane)?.anchors ?? [:]
    }

    public func layout(for messages: [ChatMessage], spoken: SpokenRange?, scroll: ScrollPhase = .idle,
                       in pane: ChatPane = .main) -> OverlayLayout? {
        panes[pane]?.layout(for: messages, spoken: spoken, scroll: scroll)
    }

    public func word(at point: CGPoint, in messages: [ChatMessage], pane: ChatPane = .main)
        -> (id: String, offset: Int, frame: CGRect?, line: CGRect?)? {
        panes[pane]?.word(at: point, in: messages)
    }

    /// Visible link labels are spoken, but the host owns their clicks.
    /// Keep the ranges in the same UTF-16 coordinates as the message.
    func linkRanges(for message: ChatMessage, in pane: ChatPane) -> [NSRange] {
        guard let passage = panes[pane]?.geometry(for: message) else { return [] }
        return passage.runs.compactMap { $0.isLink ? $0.range : nil }
    }

    public func offset(at point: CGPoint, in message: ChatMessage, pane: ChatPane = .main) -> Int? {
        word(at: point, in: [message], pane: pane)?.offset
    }

    public func bounds(for message: ChatMessage, range: NSRange, follow: Bool = false,
                       in pane: ChatPane = .main) -> [CGRect] {
        panes[pane]?.bounds(for: message, range: range, follow: follow) ?? []
    }
}

/// Confined to the ChatReader actor. Every motion sample, projection cache
/// and selection belongs to just one independently scrolling column.
private final class PaneReader {
    private var capture: Capture?
    private var passages: [String: Passage] = [:]
    private var playback: [String: Passage] = [:]
    private var lastSelection: Passage?
    private var lastScroll: (source: String, time: TimeInterval)?
    private var textFrames = TextFrames()
    private var scrollingHighlight = ScrollingHighlight()
    private var scrollingButtons = ScrollingButtons()
    private var alignment = ScrollAlignment()
    private var t3Stream = T3Code.Stream()

    func apply(_ scan: Scan) -> ChatSnapshot {
        let next = scan.capture, transcript = scan.transcript, selection = scan.selection
        var streaming = transcript.isStreaming
        if let completed = scan.t3ReplyCompleted {
            let last = transcript.passages.last?.message
            streaming = t3Stream.update(latest: last, previous: last.flatMap { passages[$0.id]?.message },
                                        active: streaming, completed: completed, now: ProcessInfo.processInfo.systemUptime)
        }
        capture = next
        scrollingHighlight = ScrollingHighlight()
        scrollingButtons = ScrollingButtons()
        alignment = ScrollAlignment()
        passages.removeAll(keepingCapacity: true)
        playback.removeAll(keepingCapacity: true)
        var messages: [ChatMessage] = []
        for passage in transcript.passages where passages[passage.message.id] == nil {
            passages[passage.message.id] = passage
            messages.append(passage.message)
        }
        textFrames.retain(Set(next.sources.keys))
        // Clicking our controls can clear the system selection. Preserve the
        // mapping for active playback while its source nodes are still present.
        if let selection { lastSelection = selection }
        if let previous = lastSelection, next.stillContains(previous) {
            passages[previous.message.id] = previous
        } else {
            lastSelection = nil
        }
        return ChatSnapshot(messages: messages, selection: selection?.message, isStreaming: streaming,
                            sessionID: next.sessionID, sessionIsGenerating: next.sessionIsGenerating)
    }

    // At most one map per message and scan. Scrolling and cursor samples
    // reuse it without hashing or comparing the entire transcript each frame.
    func geometry(for message: ChatMessage) -> Passage? {
        if let origin = message.origin, let cached = playback[message.id], cached.message.origin === origin {
            return cached
        }
        guard var result = passages[message.id]?.geometry(for: message) else { return nil }
        if capture?.inlineLinks.isEmpty == false { result = OpenCode.markingLinks(in: result) }
        playback[message.id] = result
        return result
    }

    /// Current conversation frame in Quartz coordinates, excluding the
    /// title bar, side panels, footer and composer.
    func viewport() -> CGRect? { capture?.viewport() }

    /// Chromium can return cached AXFrames for hundreds of milliseconds while
    /// scrolling. A read-only hit test requests a renderer update. Its result
    /// may be a container, so we always read geometry from the original nodes.
    func layout(for messages: [ChatMessage], spoken: SpokenRange?, scroll: ScrollPhase = .idle) -> OverlayLayout? {
        let tracking = scroll != .idle
        if !tracking || messages.isEmpty { scrollingButtons = ScrollingButtons() }
        if !tracking || spoken == nil { scrollingHighlight = ScrollingHighlight() }
        let measured = measure(tracking: tracking) { sample in
            if tracking {
                _ = sample.capture.element(at: CGPoint(x: sample.viewport.midX, y: sample.viewport.midY))
            }
            var layout = layout(for: messages, spoken: spoken, sample: sample, tracking: tracking)
            layout.pointsToBottom = OverlayLayout.pointsToBottom(content: sample.capture.transcriptContent?.frame,
                                                                viewport: sample.viewport, scrollArea: sample.scrollArea)
            return layout
        }
        guard let measured else { alignment = ScrollAlignment(); return nil }
        return alignment.present(measured, spoken: spoken, scroll: scroll,
                                 sticky: capture?.stickyMessageIDs ?? [])
    }

    /// The hit test and overlay share a frame cache for each measurement.
    /// If scrolling moved a reference line mid-read, discard the sample once.
    private func measure<Result>(tracking: Bool, _ read: (Sample) -> Result?) -> Result? {
        guard let capture, let (viewport, scrollArea) = capture.visibleArea() else { return nil }
        let sample = Sample(capture: capture, viewport: viewport, scrollArea: scrollArea)
        let result = read(sample)
        guard tracking && sample.movedDuringRead else { return result }
        return read(Sample(capture: capture, viewport: viewport, scrollArea: scrollArea))
    }

    private func buttonPositions(_ messages: [ChatMessage], in sample: Sample, checkMovement: Bool) -> [String: CGRect] {
        guard !messages.isEmpty else { return [:] }
        let layout = MessageAnchors(viewport: sample.viewport, column: sample.capture.contentColumn)
        var rows = firstLines(messages, in: sample, layout: layout, checkMovement: checkMovement)
        if sample.capture.usesSpeakerRows {
            for message in messages {
                guard let line = rows[message.id] else { continue }
                let label = sample.capture.speakerLabels[message.id]?.frame
                if message.role == .assistant && label == nil { rows[message.id] = nil; continue }
                rows[message.id] = Kiro.anchor(for: line, label: label, in: sample.viewport)
            }
        }
        if let handle = sample.capture.timelineRail?.handle?.frame {
            rows = rows.filter {
                MessageAnchors.buttonFrame(for: $0.value, in: sample.viewport, allowNarrow: true, avoiding: handle) != nil
            }
        }
        guard sample.capture.canAnchorLastLine else { return rows }
        // A ChatGPT side tab can open at the end of a long reply.
        return layout.includingClippedTurn(rows, messages: messages, first: { message in
            guard let runs = self.passages[message.id]?.runs else { return nil }
            // Xcode may have unmounted the first paragraph of a long reply.
            let first = runs.first { sample.capture.sources[$0.sourceID] != nil }
            return first.flatMap { sample.frame($0.sourceID) }
        }, last: { message in
            guard let passage = self.passages[message.id], passage.contains(message),
                  let run = passage.runs.last, run.range.length > 0,
                  let source = sample.capture.sources[run.sourceID] else { return nil }
            let end = run.sourceStart + run.range.length
            let range = (source.text as NSString).rangeOfComposedCharacterSequence(at: end - 1)
            return source.labelAttribute == nil ? source.bounds(range) : source.element.frame
        })
    }

    private func firstLines(_ messages: [ChatMessage], in sample: Sample, layout: MessageAnchors,
                            checkMovement: Bool) -> [String: CGRect] {
        let stickyIDs = sample.capture.stickyMessageIDs
        let regular = stickyIDs.isEmpty ? messages : messages.filter { !stickyIDs.contains($0.id) }
        let passages = passages
        let glyph: (ChatMessage) -> CGRect? = { message in
            guard let passage = passages[message.id], passage.contains(message),
                  let run = passage.runs.first, let source = sample.capture.sources[run.sourceID],
                  let first = source.text.utf16.dropFirst(run.sourceStart).first else { return nil }
            let length = UTF16.isLeadSurrogate(first) ? 2 : 1
            let range = NSRange(location: run.sourceStart, length: length)
            guard let box = source.bounds(range) else { return nil }
            if checkMovement && sample.glyphReference == nil && !stickyIDs.contains(message.id) {
                sample.glyphReference = (source, range, box)
            }
            return box
        }
        let frameOf: (ChatMessage) -> CGRect? = { message in
            guard let passage = passages[message.id], passage.contains(message),
                  let first = passage.runs.first, let box = sample.frame(first.sourceID) else { return nil }
            if let insets = sample.capture.sources[first.sourceID]?.insets {
                return Hermes.inset(box, by: insets)
            }
            return box
        }
        let rows: [String: CGRect]
        if !sample.capture.allowsProjection,
           let measured = scrollingButtons.positions(in: regular, layout: layout, glyph: glyph) {
            rows = measured
        } else {
            rows = layout.visible(in: regular, firstRun: frameOf)
        }
        guard !stickyIDs.isEmpty else { return rows }
        let sticky = stickyLines(messages, regular: regular, stickyIDs: stickyIDs,
                                 in: sample, layout: layout, glyph: glyph, frameOf: frameOf)
        let visible = rows.filter { id, line in
            guard let header = sample.capture.pinnedAbove[id]?.frame, header.height > 4 else { return true }
            return line.minY >= header.maxY
        }
        return layout.mergingSticky(visible, sticky: sticky)
    }

    /// Measure only sticky prompts near the visible non-sticky window so
    /// pinned prompts neither break binary search nor cause O(N) IPC.
    private func stickyLines(_ messages: [ChatMessage], regular: [ChatMessage],
                             stickyIDs: Set<String>, in sample: Sample, layout: MessageAnchors,
                             glyph: (ChatMessage) -> CGRect?,
                             frameOf: (ChatMessage) -> CGRect?) -> [String: CGRect] {
        let firstRun = sample.capture.allowsProjection ? frameOf : { glyph($0) ?? frameOf($0) }
        let lower: Int
        let upper: Int
        if regular.isEmpty {
            lower = 0
            upper = messages.count
        } else {
            let start = MessageAnchors.firstBelow(sample.viewport.minY, in: regular, firstRun: firstRun)
            let end = MessageAnchors.firstBelow(sample.viewport.maxY, in: regular, firstRun: firstRun)
            let firstRegular = regular[max(0, start.lowerBound - 1)].id
            let regularIndex = messages.firstIndex { $0.id == firstRegular } ?? 0
            // One sticky prompt owns every assistant block in its turn pair,
            // so walk back to the preceding sticky turn rather than stopping at
            // the first scrolled-off assistant block.
            lower = messages[...regularIndex].lastIndex { stickyIDs.contains($0.id) } ?? regularIndex
            if end.upperBound < regular.count,
               let stop = messages.firstIndex(where: { $0.id == regular[end.upperBound].id }) {
                upper = stop
            } else {
                upper = messages.count
            }
        }
        var result: [String: CGRect] = [:]
        for message in messages[lower..<upper] where stickyIDs.contains(message.id) {
            guard let box = firstRun(message), let row = layout.anchor(for: box) else { continue }
            result[message.id] = row
        }
        return result
    }

    private func layout(for messages: [ChatMessage], spoken: SpokenRange?, sample: Sample, tracking: Bool) -> OverlayLayout {
        let viewport = sample.viewport
        let anchors = buttonPositions(messages, in: sample, checkMovement: spoken != nil)
        guard let spoken, let passage = geometry(for: spoken.message) else {
            return OverlayLayout(viewport: viewport, anchors: anchors, word: [], sentence: [])
        }
        // The last settled layout primes the first frame of a gesture.
        let result = scrollingHighlight.resolve(spoken, in: passage, viewport: viewport) { id, range in
            // Collapsed quotes need their live clipping frame. They cannot
            // use the unrestricted, translated sentence cache.
            guard let source = sample.capture.sources[id], !source.clamped, source.clipContainers.isEmpty,
                  sample.text(id) != nil else { return nil }
            return source.bounds(range)
        }
        if case .positioned(let word, let sentence) = result, !word.isEmpty,
           !spoken.follow || word.contains(where: { WordGeometry.visiblePart(of: $0, in: viewport) != nil }) {
            let clippedWord = sample.clipOutsideSticky(word, for: spoken.message.id)
            let clippedSentence = sample.clipOutsideSticky(sentence, for: spoken.message.id)
            if !clippedWord.isEmpty || !spoken.follow {
                return OverlayLayout(viewport: viewport, anchors: anchors, word: clippedWord, sentence: clippedSentence)
            }
        }

        // Mixed layouts and auto-follow still require the individual source
        // frames. If measurement moved, retry once while tracking and keep
        // only a fresh word if the second measurement moves too.
        if case .movedDuringRead = result { sample.inconsistent = true }
        let word = bounds(in: passage, range: spoken.word, sample: sample, follow: spoken.follow && !tracking)
        var sentence: [CGRect] = []
        if !sample.inconsistent, !word.isEmpty, let range = spoken.sentence {
            sentence = bounds(in: passage, range: range, sample: sample, follow: false)
        }
        return OverlayLayout(viewport: viewport, anchors: anchors, word: word,
                             sentence: WordGeometry.sentenceLines(sentence))
    }

    /// Resolve a Quartz screen point only within the active reading, in chat
    /// order. A selected passage has its own ID and UTF-16 offsets. The frame
    /// covers only the visible word fragment under the pointer when known.
    /// The line spans contiguous visible text for hover continuity only.
    func word(at screenPoint: CGPoint, in messages: [ChatMessage])
        -> (id: String, offset: Int, frame: CGRect?, line: CGRect?)? {
        guard !messages.isEmpty else { return nil }
        let shift = alignment.bounceOffsetY
        let point = CGPoint(x: screenPoint.x, y: screenPoint.y - shift)
        return measure(tracking: true) { sample in
            guard sample.viewport.contains(screenPoint), sample.viewport.contains(point) else { return nil }
            let hit = sample.capture.hit(at: point)
            if let hit, hit.isControl || hit.isEditor || hit.role == "AXLink" { return nil }
            guard let match = word(at: point, in: messages, hit: hit, sample: sample),
                  !sample.isOccludedBySticky(point, for: match.id) else { return nil }
            return (match.id, match.offset, match.frame?.offsetBy(dx: 0, dy: shift),
                    match.line?.offsetBy(dx: 0, dy: shift))
        }
    }

    private func word(at point: CGPoint, in messages: [ChatMessage], hit: Node?,
                      sample: Sample) -> (id: String, offset: Int, frame: CGRect?, line: CGRect?)? {
        // A reliable leaf lets us skip frame queries for every other run.
        // Chromium can also return a container or a stale hit from a scroll.
        let sourceID = hit.flatMap { node in
            sample.frame(node.id)?.contains(point) == true ? node.id : nil
        }
        let candidates: [ChatMessage]
        if sourceID != nil {
            candidates = messages
        } else if sample.capture.stickyMessageIDs.isEmpty {
            candidates = Array(MessageAnchors.candidates(at: point.y, in: messages) {
                passages[$0.id]?.runs.first.flatMap { sample.frame($0.sourceID) }
            })
        } else {
            let stickyIDs = sample.capture.stickyMessageIDs
            let regular = messages.filter { !stickyIDs.contains($0.id) }
            var matched = Set(MessageAnchors.candidates(at: point.y, in: regular) {
                passages[$0.id]?.runs.first.flatMap { sample.frame($0.sourceID) }
            }.map(\.id))
            if regular.isEmpty {
                matched.formUnion(stickyIDs)
            } else {
                if let first = messages.firstIndex(where: { matched.contains($0.id) }),
                   let preceding = messages[..<first].lastIndex(where: { stickyIDs.contains($0.id) }) {
                    matched.insert(messages[preceding].id)
                }
                if let first = messages.firstIndex(where: { matched.contains($0.id) }),
                   let last = messages.lastIndex(where: { matched.contains($0.id) }) {
                    for message in messages[first...last] where stickyIDs.contains(message.id) {
                        matched.insert(message.id)
                    }
                }
            }
            candidates = messages.filter { matched.contains($0.id) }
        }
        for message in candidates.reversed() {
            // A direct hit searches all turns. Avoid rebuilding any maps for
            // unrelated turns in a long conversation after each discovery.
            if let sourceID, passages[message.id]?.runs.contains(where: { $0.sourceID == sourceID }) != true {
                continue
            }
            guard let passage = geometry(for: message) else { continue }
            let limit = NSRange(location: 0, length: message.text.utf16.count)
            for (index, run) in passage.runs.enumerated() {
                guard sourceID == nil ? !run.isLink : run.sourceID == sourceID,
                      let frame = sample.frame(run.sourceID), frame.contains(point) else { continue }
                if let rendered = sample.rendered(run, within: limit) {
                    if !run.isLink, let word = rendered.hit(at: point) {
                        let line = passage.hoverLine(at: index, line: word.line) {
                            sample.rendered($0, within: limit)?.rectangles ?? []
                        }
                        return (message.id, run.messageOffset(for: word.offset), word.frame, line)
                    }
                    // A wrapped link's AXStaticText can claim nearby prose
                    // in the empty corners of its frame. Only reconsider
                    // the measured gap, never a click on the link itself.
                    if sourceID != nil, rendered.inWrappedGap(at: point) {
                        return self.word(at: point, in: [message], hit: nil, sample: sample)
                    }
                    continue
                }
                guard !run.isLink, sample.capture.allowsProjection, let current = sample.text(run.sourceID),
                      let source = sample.capture.sources[run.sourceID] else { continue }
                let visible = frame.intersection(source.visibleArea(frame: frame, viewport: sample.viewport))
                guard visible.contains(point) else { continue }
                let element = source.element
                let native = element.range(at: point)
                let full = textFrames.resolve(id: run.sourceID, text: current, frame: frame,
                                              previous: run.previousID.flatMap(sample.frame), scrollArea: sample.scrollArea)
                guard full != nil || native != nil else { continue }
                if let word = run.wordHit(at: point, in: current, message: message, frame: full?.frame ?? frame,
                                          previous: full?.previous, native: native, nativeBounds: element.bounds) {
                    return (message.id, word.offset, word.frame?.intersection(visible), word.line?.intersection(visible))
                }
            }
        }
        return nil
    }

    func bounds(for message: ChatMessage, range: NSRange, follow: Bool = false) -> [CGRect] {
        let spoken = SpokenRange(message: message, word: range, sentence: nil, follow: follow)
        return layout(for: [], spoken: spoken)?.word ?? []
    }

    private func bounds(in passage: Passage, range: NSRange, sample: Sample, follow: Bool) -> [CGRect] {
        let length = passage.message.text.utf16.count
        guard range.location >= 0, range.length > 0, range.location <= length,
              range.length <= length - range.location else { return [] }
        var rects: [CGRect] = []
        for (index, run) in passage.runs.enumerated() {
            guard let local = run.localRange(for: range), let source = sample.capture.sources[run.sourceID],
                  let frame = sample.frame(run.sourceID), let current = sample.text(run.sourceID) else { continue }
            let clipped: Bool
            let visible = source.visibleArea(frame: frame, viewport: sample.viewport)
            if let rendered = RenderedText(in: current, range: local, viewport: visible, bounds: source.bounds) {
                rects += rendered.rectangles
                // AXBoundsForRange is unclipped even when the element's
                // AXFrame is truncated to one pixel by the scroll area.
                clipped = !sample.viewport.contains(frame) || frame.height <= 4
            } else if sample.capture.allowsProjection || source.useMarker {
                // A link exposed only as a button may have a label and
                // a frame but no text element that supports range queries.
                let full = textFrames.resolve(id: run.sourceID, text: current, frame: frame,
                                              previous: run.previousID.flatMap(sample.frame), scrollArea: sample.scrollArea)
                if let full {
                    let contentFrame = Hermes.inset(full.frame, by: source.insets)
                    let segments = WordGeometry.rectangles(in: current, range: local, frame: contentFrame,
                                                          previous: full.previous, native: nil, code: run.isCode,
                                                          leadingIcon: source.leadingIcon)
                    rects += segments.compactMap { WordGeometry.visiblePart(of: $0, in: visible) }
                }
                clipped = full.map { !sample.viewport.contains($0.frame) } ?? true
            } else {
                // During Chromium's initial layout pass no measured glyphs
                // exist yet. Do not mix a guessed line with native positions.
                clipped = !sample.viewport.intersects(frame) || frame.height <= 4
            }
            if !rects.isEmpty {
                rects = sample.clipOutsideSticky(rects, for: passage.message.id)
            }
            if follow, rects.isEmpty, clipped, sample.capture.canFollow,
               !source.clamped || !frame.intersects(sample.viewport) || frame.height <= 4 {
                let now = ProcessInfo.processInfo.systemUptime
                if lastScroll?.source != run.sourceID || now - (lastScroll?.time ?? 0) > 1 {
                    let target = sample.followTarget(in: passage, at: index, source: source, range: local)
                    AXUIElementPerformAction(target, "AXScrollToVisible" as CFString)
                    lastScroll = (run.sourceID, now)
                }
                break
            }
        }
        return rects
    }
}

private final class Sample {
    let capture: Capture
    let viewport: CGRect
    let scrollArea: CGRect
    private var frames: [String: CGRect] = [:]
    private var texts: [String: String] = [:]

    init(capture: Capture, viewport: CGRect, scrollArea: CGRect) {
        self.capture = capture
        self.viewport = viewport
        self.scrollArea = scrollArea
    }

    // Chromium considers a word underneath the composer visible. Asking it
    // to reveal that word is a no-op. Reveal a nearby line beyond the actual
    // scroll area instead, without changing the spoken or highlighted range.
    func followTarget(in passage: Passage, at index: Int, source: Capture.Source, range: NSRange) -> AXUIElement {
        let target = passage.followTarget(at: index, word: source.bounds(range),
                                          viewport: viewport, scrollArea: scrollArea,
                                          transcript: capture.orderedPassages) { run in
            guard let candidate = self.capture.sources[run.sourceID], !candidate.clamped else { return nil }
            // AXScrollToVisible targets this whole element. Its first
            // character may be close while its center is many lines away.
            return candidate.bounds(NSRange(location: 0, length: candidate.text.utf16.count))
        }
        return capture.sources[target.sourceID]?.element ?? source.element
    }

    private var reference: (id: String, frame: CGRect)?
    var glyphReference: (source: Capture.Source, range: NSRange, box: CGRect)?
    var inconsistent = false

    var movedDuringRead: Bool {
        if inconsistent { return true }
        if let glyphReference {
            return glyphReference.source.bounds(glyphReference.range) != glyphReference.box
        }
        guard let reference else { return false }
        return capture.sources[reference.id]?.element.frame != reference.frame
    }

    func frame(_ id: String) -> CGRect? {
        if let cached = frames[id] { return cached }
        guard let frame = capture.sources[id]?.element.frame else { return nil }
        if reference == nil && frame.height > 4 && frame.intersects(viewport) {
            reference = (id, frame)
        }
        frames[id] = frame
        return frame
    }

    func text(_ id: String) -> String? {
        if let cached = texts[id] { return cached }
        texts[id] = capture.sources[id]?.currentText
        return texts[id]
    }

    func rendered(_ run: Passage.Run, within limit: NSRange) -> RenderedText? {
        guard let local = run.localRange(for: limit), let current = text(run.sourceID),
              let source = capture.sources[run.sourceID], let frame = frame(run.sourceID) else { return nil }
        let visible = source.visibleArea(frame: frame, viewport: viewport)
        return RenderedText(in: current, range: local, viewport: visible, bounds: source.bounds)
    }

    private lazy var historyPanel = capture.timelineRail?.visiblePanel

    private lazy var codeHeaders = capture.codeHeaders.compactMap(\.frame).filter {
        $0.height > 4 && viewport.intersects($0)
    }

    func isOccludedBySticky(_ point: CGPoint, for messageID: String) -> Bool {
        if historyPanel?.contains(point) == true || codeHeaders.contains(where: { $0.contains(point) }) { return true }
        let baseID = messageID.components(separatedBy: ":selection:").first ?? messageID
        guard !capture.stickyMessageIDs.isEmpty, !capture.stickyMessageIDs.contains(baseID),
              let sticky = stickyOccluder(for: baseID) else { return false }
        return sticky.contains(point)
    }

    /// A sticky user prompt stays pinned inside its turn pair and floats over
    /// assistant lines scrolling underneath. Only the immediately preceding
    /// sticky prompt in transcript order can cover a given assistant message.
    func clipOutsideSticky(_ rects: [CGRect], for messageID: String) -> [CGRect] {
        var rects = rects
        for header in codeHeaders where !rects.isEmpty {
            rects = rects.compactMap { WebChatPane.clip($0, below: header) }
        }
        if !rects.isEmpty, let panel = historyPanel {
            rects = rects.flatMap { OpenCode.visibleParts(of: $0, beside: panel) }
        }
        if !rects.isEmpty, let jump = capture.jumpControl?.frame {
            rects = rects.flatMap { OpenCode.visibleParts(of: $0, beside: jump) }
        }
        let baseID = messageID.components(separatedBy: ":selection:").first ?? messageID
        guard !rects.isEmpty, !capture.stickyMessageIDs.isEmpty,
              !capture.stickyMessageIDs.contains(baseID),
              let sticky = stickyOccluder(for: baseID) else { return rects }
        if capture.pinnedAbove[baseID] != nil {
            return rects.compactMap { WebChatPane.clip($0, below: sticky) }
        }
        return rects.compactMap { Hermes.clip($0, outside: sticky) }
    }

    private func stickyOccluder(for baseID: String) -> CGRect? {
        if !capture.pinnedAbove.isEmpty {
            guard let header = capture.pinnedAbove[baseID]?.frame, header.height > 4,
                  header.intersects(viewport) else { return nil }
            return header
        }
        guard let index = capture.orderedPassages.firstIndex(where: { $0.message.id == baseID }),
              let sticky = capture.orderedPassages[..<index].last(where: { capture.stickyMessageIDs.contains($0.message.id) }),
              let run = sticky.runs.first, let box = frame(run.sourceID),
              box.height >= 10, box.intersects(viewport) else { return nil }
        return box
    }
}

private extension AXUIElement {
    func value(_ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(self, name as CFString, &result)
        return result
    }

    func element(_ name: String) -> AXUIElement? {
        guard let item = value(name), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }

    func parameter(_ name: String, _ input: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(self, name as CFString, input, &result)
        return result
    }

    func rect(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &result), !result.isEmpty, !result.isInfinite else { return nil }
        return result
    }

    var frame: CGRect? {
        if let frame = rect(value("AXFrame")) { return frame }
        guard let p = value("AXPosition"), let s = value("AXSize"),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func range(at point: CGPoint) -> NSRange? {
        var position = point
        var range = CFRange()
        guard let input = AXValueCreate(.cgPoint, &position), let result = parameter("AXRangeForPosition", input),
              CFGetTypeID(result) == AXValueGetTypeID(), AXValueGetValue(result as! AXValue, .cfRange, &range),
              range.location >= 0, range.length > 0, range.location <= Int.max - range.length else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    func bounds(_ range: NSRange) -> CGRect? {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let input = AXValueCreate(.cfRange, &cfRange) else { return nil }
        return rect(parameter("AXBoundsForRange", input))
    }
}

private final class Capture {
    struct Source {
        let element: AXUIElement
        let text: String
        let useMarker: Bool
        let headingDocument: AXUIElement?
        let clipContainers: [AXUIElement]
        let pinnedAbove: AXUIElement?
        let labelAttribute: String?
        private let textAttribute: String
        let leadingIcon: Bool
        let clamped: Bool
        let insets: NSEdgeInsets

        init?(_ element: AXUIElement, useMarker: Bool, clamped: Bool, headingDocument: AXUIElement? = nil,
              clipContainers: [AXUIElement] = [], pinnedAbove: AXUIElement? = nil,
              insets: NSEdgeInsets = NSEdgeInsets(), labelAttribute: String? = nil) {
            self.labelAttribute = labelAttribute
            self.clipContainers = clipContainers
            self.pinnedAbove = pinnedAbove
            self.headingDocument = headingDocument
            self.clamped = clamped
            self.insets = insets
            textAttribute = labelAttribute ?? (headingDocument == nil ? "AXValue" : "AXTitle")
            guard let value = Self.read(element, useMarker: useMarker, attribute: textAttribute) else { return nil }
            self.element = element
            text = value.text
            leadingIcon = value.leadingIcon
            self.useMarker = useMarker
        }

        // Rune headings expose only AXTitle locally. Resolve their first
        // character in the timeline on each sample, since earlier rows can
        // unmount and change document offsets during playback.
        func bounds(_ range: NSRange) -> CGRect? {
            // Native button labels are audible but have no glyph API.
            guard labelAttribute == nil else { return nil }
            guard let document = headingDocument else { return element.bounds(range) }
            guard let frame = element.frame, frame.width > 1, frame.height > 4,
                  let start = document.range(at: CGPoint(x: frame.minX + 0.25, y: frame.minY + 1)),
                  start.location <= Int.max - NSMaxRange(range),
                  let box = document.bounds(NSRange(location: start.location + range.location, length: range.length)),
                  frame.intersects(box) else { return nil }
            return box
        }

        // Narrow panes can collapse a quoted passage. Chromium continues
        // returning glyphs underneath the expand button and the next paragraph.
        // Native glyphs, projected glyphs and hit testing must use the same
        // clipping chain, including horizontally scrolled code in a folded prompt.
        func visibleArea(frame: CGRect, viewport: CGRect) -> CGRect {
            var visible = clamped ? viewport.intersection(frame) : viewport
            for container in clipContainers {
                guard let box = container.frame else { return .null }
                visible = visible.intersection(box)
            }
            if let cover = pinnedAbove?.frame, cover.intersects(visible) {
                visible = visible.divided(atDistance: cover.maxY - visible.minY, from: .minYEdge).remainder
            }
            return visible
        }

        // A link button's AXTitle can describe its destination. Its text
        // marker range provides the displayed label, also used for selection.
        private static func read(_ element: AXUIElement, useMarker: Bool, attribute: String) -> (text: String, leadingIcon: Bool)? {
            guard useMarker else { return (element.value(attribute) as? String).map { ($0, false) } }
            guard let markers = element.parameter("AXTextMarkerRangeForUIElement", element),
                  let raw = element.parameter("AXStringForTextMarkerRange", markers) as? String,
                  let label = Node.visibleLinkLabel(raw) else { return nil }
            return (label, raw.hasPrefix("\u{fffc}"))
        }

        var currentText: String? {
            guard let current = Self.read(element, useMarker: useMarker, attribute: textAttribute),
                  current.leadingIcon == leadingIcon, current.text.utf16.starts(with: text.utf16) else { return nil }
            return current.text
        }
    }

    let app: AXUIElement
    let window: AXUIElement
    private(set) var canAnchorLastLine = false
    // Keep the order of this pane's live messages even when Play buttons
    // are hidden. The playback map alone has no neighboring messages.
    private(set) var orderedPassages: [Passage] = []
    private(set) var stickyMessageIDs: Set<String> = []
    private(set) var pinnedAbove = [String: AXUIElement]()
    private var region: AXUIElement?
    private(set) var sessionID: String?
    private(set) var sessionIsGenerating: Bool?
    private var selectionRoot: AXUIElement?
    private var container: AXUIElement?
    private var neighbors: [AXUIElement] = []
    private(set) var transcriptContent: AXUIElement?
    private(set) var column: AXUIElement?
    var contentColumn: CGRect? {
        guard let frame = column?.frame else { return nil }
        switch host {
        case .vsCode: return VSCode.contentColumn(in: frame)
        case .cursor: return Cursor.contentColumn(in: frame)
        case .devin: return Devin.contentColumn(in: frame)
        case .t3Code: return T3Code.contentColumn(in: frame, avoiding: gutterControls.compactMap(\.frame))
        default: return frame
        }
    }
    private var hasHermesTurnColumn = false
    private var topInset: CGFloat = 0
    private var header: AXUIElement?
    private var footer: AXUIElement?
    private var gutterControls = [AXUIElement]()
    private(set) var codeHeaders = [AXUIElement]()
    /// VS Code keeps the transparent history popup in the AX hit tree.
    /// Its small handle stays interactive even when the popup ignores clicks.
    struct TimelineRail {
        let rail: AXUIElement
        var handle: AXUIElement?
        var panel: AXUIElement?

        init(_ rail: AXUIElement) {
            self.rail = rail
            for child in rail.value("AXChildren") as? [AXUIElement] ?? [] {
                let classes = child.value("AXDOMClassList") as? [String] ?? []
                if classes.contains("prompt-timeline-gutter-rest") { handle = child }
                if classes.contains("prompt-timeline-gutter-panel") { panel = child }
            }
        }

        var visiblePanel: CGRect? {
            guard let classes = rail.value("AXDOMClassList") as? [String], classes.contains("revealed") else { return nil }
            return panel?.frame
        }

        func isHiddenHit(_ element: AXUIElement) -> Bool {
            guard let panel, visiblePanel == nil else { return false }
            var owner: AXUIElement? = element
            for _ in 0..<5 {
                guard let current = owner else { break }
                if CFEqual(current, panel) { return true }
                owner = current.element("AXParent")
            }
            return false
        }
    }

    private(set) var speakerLabels = [String: AXUIElement]()
    private(set) var timelineRail: TimelineRail?
    private(set) var jumpControl: AXUIElement?
    private var remainingNodes = 12_000
    private let pid: pid_t
    private let host: ChatApp
    var usesSpeakerRows: Bool { host == .kiro }
    private var legacy: Bool { host == .legacyChatGPT }
    let allowsProjection: Bool
    private var editors: [AXUIElement] = []
    private(set) var inlineLinks = [String: [NSRange]]()
    private(set) var sources: [String: Source] = [:]
    var canFollow: Bool { NSRunningApplication.current.isActive || app.value("AXFrontmost") as? Bool == true }

    init(target: ChatTarget) throws {
        pid = target.pid
        host = target.app
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        allowsProjection = target.app == .legacyChatGPT ||
            (![ChatApp.openCode, .xcode].contains(target.app) && TextLayoutAccess.enabled(on: app) != true)
        guard let window = app.element("AXFocusedWindow") ?? app.element("AXMainWindow") else {
            throw ChatAccessError.noWindow
        }
        self.window = window
    }

    func element(at point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
        return hit
    }

    func hit(at point: CGPoint) -> Node? {
        guard let hit = element(at: point), let role = hit.value("AXRole") as? String else { return nil }
        if let rail = timelineRail, rail.panel?.frame?.contains(point) == true, rail.isHiddenHit(hit) { return nil }
        if let jumpControl, jumpControl.frame?.contains(point) == true {
            return Node(id: "", role: "AXButton")
        }
        // Rune returns AXLink even for plain words beside a wrapped
        // caption. Resolve hits against the parent's measured runs only
        // when that specific caption is accounted for in the source.
        if host == .openCode, role == "AXLink", let parent = hit.element("AXParent"),
           let label = hit.value("AXTitle") as? String {
            let id = nodeID(parent, chromeID: nil)
            if let source = sources[id], let ranges = inlineLinks[id],
               ranges.contains(where: { (source.text as NSString).substring(with: $0) == label }) {
                return Node(id: id, role: "AXStaticText")
            }
        }
        return Node(id: nodeID(hit, chromeID: hit.value("ChromeAXNodeId")), role: role)
    }

    func viewport() -> CGRect? { visibleArea()?.viewport }

    func visibleArea() -> (viewport: CGRect, scrollArea: CGRect)? {
        guard let current = app.element("AXFocusedWindow") ?? app.element("AXMainWindow"),
              CFEqual(current, window), window.value("AXMinimized") as? Bool != true,
              let frame = window.frame, let regionFrame = region?.frame else { return nil }
        var clipped = regionFrame.intersection(frame)
        for neighbor in neighbors {
            guard let box = neighbor.frame else { continue }
            clipped = host.isHermes ? Hermes.clip(clipped, before: box)
                                    : Antigravity.clip(clipped, before: box)
        }
        if topInset > 0 {
            let covered = max(0, regionFrame.minY + topInset - clipped.minY)
            clipped = clipped.divided(atDistance: covered, from: .minYEdge).remainder
        }
        if let top = header?.frame, top.intersects(clipped) {
            clipped = clipped.divided(atDistance: top.maxY - clipped.minY, from: .minYEdge).remainder
        } else if host.isHermes {
            clipped = Hermes.clipTitlebar(clipped, in: frame)
        }
        if let bottom = footer?.frame, bottom.intersects(clipped) {
            clipped = clipped.divided(atDistance: clipped.maxY - bottom.minY, from: .maxYEdge).remainder
        }
        return clipped.isEmpty ? nil : (clipped, regionFrame)
    }

    func stillContains(_ selection: Passage) -> Bool {
        let text = selection.message.text as NSString
        return !selection.runs.isEmpty && selection.runs.allSatisfy { run in
            guard let source = sources[run.sourceID] else { return false }
            let original = source.text as NSString
            let local = NSRange(location: run.sourceStart, length: run.range.length)
            return NSMaxRange(local) <= original.length
                && original.substring(with: local).utf16.elementsEqual(text.substring(with: run.range).utf16)
        }
    }

    /// The Chromium marker can span the whole web view, even when requested
    /// on a region. Reject editor selections and match only known turn text.
    func selection(in transcript: Transcript, checkBounds: Bool) -> Passage? {
        if host == .xcode { return xcodeSelection(in: transcript) }
        guard let region = selectionRoot ?? region else { return nil }
        for editor in editors {
            guard let value = editor.value("AXSelectedTextRange"), CFGetTypeID(value) == AXValueGetTypeID() else { continue }
            var range = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &range), range.length > 0 { return nil }
        }
        if let focus = app.element("AXFocusedUIElement"), let role = focus.value("AXRole") as? String,
           Node(id: "", role: role).isEditor { return nil }
        if checkBounds, let markers = region.value("AXSelectedTextMarkerRange"),
           let bounds = region.rect(region.parameter("AXBoundsForTextMarkerRange", markers)),
           let area = region.frame, !area.intersects(bounds) { return nil }
        var selected = region.value("AXSelectedText") as? String
        if selected?.isEmpty != false, let markers = region.value("AXSelectedTextMarkerRange") {
            selected = region.parameter("AXStringForTextMarkerRange", markers) as? String
        }
        guard let value = selected?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let matches = transcript.passages.compactMap { $0.selected(value) }
        guard matches.count > 1, let viewport = viewport() else { return matches.first }
        // Repeated answers can otherwise send auto-follow to an earlier turn.
        let visible = matches.filter { match in
            match.runs.contains { run in
                guard let frame = sources[run.sourceID]?.element.frame else { return false }
                return frame.intersection(viewport).height > 5
            }
        }
        if visible.count == 1 { return visible[0] }
        return Passage(message: matches[0].message, runs: [])
    }

    func discover(xcodeReplies: inout [ChatPane: [Transcript.Blocks]]) throws -> [ChatPane: Scan] {
        if host == .xcode { return try xcodePanes(previous: &xcodeReplies) }
        if host == .chatGPT { return try chatGPTPanes() }
        if host == .antigravity { return try antigravityPanes() }
        if host.isHermes { return try hermesPanes() }
        if host == .claude { return try claudePanes() }
        if host == .openCode { return try openCodePanes() }
        if host == .devin { return try webPanes(Devin.self) }
        if host == .t3Code { return try webPanes(T3Code.self) }
        if host == .cursor { return try webPanes(Cursor.self) }
        if host == .kiro { return try webPanes(Kiro.self) }
        if host == .vsCode { return try webPanes(VSCode.self) }
        guard let node = try read(window, depth: 0, inThread: false, inFooter: false) else {
            throw ChatAccessError.busy
        }
        return [.main: Scan(capture: self, transcript: Transcript(node))]
    }

    private init(windowOf parent: Capture, region: AXUIElement, pane: ChatPane) {
        app = parent.app
        window = parent.window
        host = parent.host
        pid = parent.pid
        allowsProjection = parent.allowsProjection
        self.region = region
        canAnchorLastLine = pane.canAnchorLastLine(in: host)
    }

    private func chatGPTPanes() throws -> [ChatPane: Scan] {
        var panes = [ChatPane: Scan]()
        func locate(_ element: AXUIElement, depth: Int, path: ChatGPTPath) throws {
            guard let (node, children) = try metadata(element, depth: depth) else { return }
            if node.subrole == "AXLandmarkBanner", path == .shell { header = element }
            guard let path = path.entering(node) else { return }
            if let id = path.pane(for: node, conversation:
                (element.value("AXTitle") as? String)?.lowercased() == "conversation") {
                guard panes[id] == nil, let frame = element.frame, frame.width > 1, frame.height > 1,
                      window.frame?.intersects(frame) == true else { return }
                let pane = Capture(windowOf: self, region: element, pane: id)
                if let root = try pane.read(element, depth: depth, inThread: true, inFooter: false) {
                    let transcript = Transcript(root, pane: id)
                    pane.orderedPassages = transcript.passages
                    panes[id] = Scan(capture: pane, transcript: transcript)
                }
                return
            }
            for child in children { try locate(child, depth: depth + 1, path: path) }
        }
        try locate(window, depth: 0, path: .shell)
        for scan in panes.values { scan.capture.header = header }
        return panes
    }

    func focusedPane(in panes: [ChatPane: Scan]) -> ChatPane? {
        guard panes.count > 1 else { return panes.keys.first }
        guard let focus = app.element("AXFocusedUIElement") else { return nil }
        var ancestor: AXUIElement? = focus
        for _ in 0..<96 {
            guard let item = ancestor else { break }
            for (id, scan) in panes {
                if let region = scan.capture.container ?? scan.capture.region, CFEqual(item, region) { return id }
            }
            ancestor = item.element("AXParent")
        }
        // The tab strip and compact composers can be outside the scroller.
        guard let frame = focus.frame else { return nil }
        let matches = panes.filter {
            guard let region = $0.value.capture.region?.frame else { return false }
            return region.minX <= frame.minX && frame.maxX <= region.maxX
        }
        return matches.count == 1 ? matches.keys.first : nil
    }

    private func nodeID(_ element: AXUIElement, chromeID: AnyObject?) -> String {
        // Each out-of-process webview numbers Chromium nodes independently.
        if host == .kiro { return "\(pid):\(CFHash(element))" }
        let key = chromeID as? String ?? String(CFHash(element))
        return "\(pid):\(key)"
    }

    /// Batch metadata in one IPC round trip. AXValue is queried only on
    /// transcript text leaves, never on a composer or sidebar.
    private func metadata(_ element: AXUIElement, depth: Int) throws -> (Node, [AXUIElement])? {
        guard depth < 96 else { return nil }
        guard remainingNodes > 0, !Task.isCancelled else { throw ChatAccessError.busy }
        remainingNodes -= 1
        let native = host == .openCode || host == .xcode
        let names = ["AXRole", "AXSubrole", native ? "AXIdentifier" : "AXDOMClassList", "ChromeAXNodeId", "AXChildren"]
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &result)
        if status == .cannotComplete { throw ChatAccessError.busy }
        guard let attrs = result as? [AnyObject], attrs.count == names.count, let role = attrs[0] as? String else {
            return nil
        }
        let node = Node(id: nodeID(element, chromeID: attrs[3]), role: role, subrole: attrs[1] as? String ?? "",
                        classes: Set(attrs[2] as? [String] ?? []),
                        identifier: native && role != "AXLink" ? attrs[2] as? String ?? "" : "")
        return (node, attrs[4] as? [AXUIElement] ?? [])
    }

    private func read(_ element: AXUIElement, depth: Int, inThread: Bool, inFooter: Bool,
                      clamped: Bool = false, clipContainers: [AXUIElement] = [],
                      pinnedAbove: AXUIElement? = nil) throws -> Node? {
        guard let (info, descendants) = try metadata(element, depth: depth) else { return nil }
        var node = info
        var children = descendants
        let role = node.role
        if host == .kiro {
            if node.classes.contains("kiro-markdown-file-path") {
                node = Node(id: node.id, role: "AXLink")
            }
            guard !Kiro.excluded(node), role != "AXWebArea" else { return nil }
            if Kiro.code(node) { node.classes.insert("block") }
        }
        if host == .vsCode {
            guard !VSCode.excluded(node), !VSCode.usesIdentifier(node), role != "AXWebArea" else { return nil }
        }
        if host == .cursor {
            guard !Cursor.excluded(node), !Cursor.isRow(node), role != "AXWebArea" else { return nil }
        }
        if host == .devin {
            guard !Devin.excluded(node), !Devin.isEditor(node), !Devin.isRow(node),
                  role != "AXWebArea" else { return nil }
        }
        if host == .t3Code {
            if T3Code.isStickyHeader(node) {
                codeHeaders.append(element)
                return nil
            }
            guard !T3Code.excluded(node), !T3Code.isSpeaker(node), !T3Code.isComposer(node),
                  role != "AXWebArea" else { return nil }
            if node.classes == ["outline-none"] { node.classes.removeAll() }
        }
        let heading = host == .openCode && role == "AXHeading"
        if host == .openCode {
            if node.isLink || node.identifier == "code-actions" || node.identifier == "turn-heading" { return nil }
            if heading { node = Node(id: node.id, role: "AXStaticText", identifier: node.identifier) }
        }
        if host == .claude {
            if Claude.excluded(node) || node.classes.contains("sr-only") { return nil }
            // Executable fences keep the source and terminal in separate
            // subtrees. Never query sibling values when source is marked.
            if node.classes.contains("epitaxy-codeblock"), let source = children.first(where: {
                ($0.value("AXDOMClassList") as? [String])?.contains("epitaxy-codeblock-source") == true
            }) { children = [source] }
        }
        if host == .antigravity && Antigravity.excluded(node) { return nil }
        if host.isHermes && Hermes.excluded(node) { return nil }
        if host == .chatGPT || host == .legacyChatGPT, node.subrole == "AXLandmarkBanner" { header = element }
        if node.isEditor { editors.append(element) }
        guard !node.excluded else { return nil }
        if (host == .chatGPT || host.isHermes), inThread, node.role == "AXWebArea" { return nil }
        let nativeScroll = legacy && !inThread && role == "AXScrollArea"
        let active = inThread || nativeScroll
        if active, host == .chatGPT || host == .legacyChatGPT, node.isFooter { footer = element }
        // The inner flex column excludes side padding and spans both speakers.
        // Keep its AX reference so resizing or moving ChatGPT takes effect on
        // the next position sample without waiting for another tree walk.
        if active, node.classes.contains(where: { $0.hasPrefix("transcriptContent-") }) {
            // The outer content ends flush with the composer. The inner
            // column ends above it by the chat's bottom padding.
            transcriptContent = element
            if column == nil { column = children.first }
        }
        if active, node.classes.contains("electron:transcript-description-color") {
            column = element
        }
        if active, host.isHermes {
            if Hermes.isMessageGroup(node) || Hermes.isTurnPair(node) {
                column = element
                hasHermesTurnColumn = true
            } else if !hasHermesTurnColumn && Hermes.isAssistantMarkdown(node) {
                column = element
            }
        }
        if node.suppliesText(hasChildren: !children.isEmpty) {
            guard active, !inFooter,
                  let source = Source(element, useMarker: node.isLink || node.isUserBubbleControl,
                                      clamped: clamped, headingDocument: heading ? selectionRoot : nil,
                                      clipContainers: clipContainers, pinnedAbove: pinnedAbove,
                                      insets: host.isHermes ? Hermes.bubbleInsets(for: node) : NSEdgeInsets()) else { return nil }
            node.text = source.text
            sources[node.id] = source
            if host == .openCode && !children.isEmpty {
                let labels = children.compactMap { child -> (String, CGRect?)? in
                    guard child.value("AXRole") as? String == "AXLink",
                          let label = child.value("AXTitle") as? String else { return nil }
                    return (label, child.frame)
                }
                let links = OpenCode.links(in: node.text, labels: labels, bounds: source.bounds)
                node.inlineLinks = links
                if !links.isEmpty { inlineLinks[node.id] = links }
            }
        } else if node.isControl && !node.isLink && !node.isUserBubbleControl {
            guard host == .chatGPT || host == .legacyChatGPT, active, role == "AXButton" else { return nil }
            node.text = element.value("AXTitle") as? String ?? ""
        } else if role == "AXListMarker" {
            guard active, !inFooter else { return nil }
            node.text = element.value("AXValue") as? String ?? ""
        } else {
            if active, role == "AXHeading" { node.text = element.value("AXTitle") as? String ?? "" }
            if active, role == "AXTable", let headers = element.value("AXColumnHeaderUIElements") as? [AXUIElement] {
                node.columnHeaders = Set(headers.map { cell in
                    nodeID(cell, chromeID: cell.value("ChromeAXNodeId"))
                })
            }
            if active, legacy, role == "AXGroup" { node.text = element.value("AXDescription") as? String ?? "" }
            let clamp = clamped
                || host == .chatGPT && node.classes.contains { $0.hasPrefix("line-clamp-") }
                || host.isHermes && node.classes.contains("sticky-human-clamp")
                || host == .claude && node.classes.contains("cds-message-folded")
            var clips = clipContainers
            if host == .openCode && role == "AXScrollArea" || host == .devin && Devin.isFence(node)
                || host == .t3Code && T3Code.clips(node)
                || host == .cursor && Cursor.clips(node)
                || host == .kiro && Kiro.clips(node)
                || host == .vsCode && VSCode.clips(node) {
                clips.append(element)
            }
            for child in children {
                if let item = try read(child, depth: depth + 1, inThread: active,
                                       inFooter: inFooter || node.isFooter, clamped: clamp,
                                       clipContainers: clips, pinnedAbove: pinnedAbove) {
                    node.children.append(item)
                }
            }
        }
        if host == .openCode { OpenCode.normalize(&node) }
        if host == .devin || host == .kiro {
            Devin.groupCodeLines(in: &node) { sources[$0]?.bounds(NSRange(location: 0, length: 1)) }
        }
        if nativeScroll {
            // Never infer alternating roles from arbitrary native scroll views.
            guard !Transcript(node).passages.isEmpty else { return nil }
            region = element
        }
        return node
    }
}

private extension Capture {
    /// Walk only structural metadata in the editor. Even within a message
    /// history, wait for an identified speaker and prose block before reading.
    func webPanes(_ parser: any WebChatParser.Type) throws -> [ChatPane: Scan] {
        var elements = [String: AXUIElement]()
        func outline(_ element: AXUIElement, depth: Int, inWeb: Bool, composer: Bool) throws -> Node? {
            guard let (info, children) = try metadata(element, depth: depth) else { return nil }
            let web = info.role == "AXWebArea"
            guard !info.isLink, info.role != "AXStaticText" else { return nil }
            if web && inWeb {
                guard host == .kiro, Kiro.isAgentFrame(element.value("AXURL") as? URL) else { return nil }
            }
            func labels() -> [String] {
                let names = host == .kiro ? ["AXDescription", "AXTitle", "AXHelp"] : ["AXDescription", "AXTitle"]
                return names.compactMap { element.value($0) as? String }
            }
            var node = info
            if parser.usesIdentifier(node) {
                node.identifier = element.value("AXDOMIdentifier") as? String ?? ""
            }
            if node.role == "AXButton" && !parser.tracksButton(node) {
                guard composer, let label = labels().first(where: parser.activeActions.contains) else { return nil }
                node.text = label
                return node
            }
            var input = composer
            switch parser.identify(node, labels: labels) {
            case .ignore: return nil
            case .editor:
                guard composer else { return nil }
                elements[node.id] = element
                return node
            case .body:
                elements[node.id] = element
                return node
            case .controlIcon(let icon):
                // Request the marker only on the identified send control,
                // never on its parent, which includes the unsent draft.
                if let range = element.parameter("AXTextMarkerRangeForUIElement", element),
                   element.parameter("AXStringForTextMarkerRange", range) as? String == icon {
                    node.text = icon
                }
            case .speaker(let label): node.text = label
            case .composer: input = true
            case .container: break
            }
            // Native window chrome and the renderer can both assign the
            // same numeric node ID. Only a web descendant can own a pane.
            if inWeb { elements[node.id] = element }
            for child in children {
                if let item = try outline(child, depth: depth + 1, inWeb: web || inWeb, composer: input) {
                    node.children.append(item)
                }
            }
            return node
        }
        guard let root = try outline(window, depth: 0, inWeb: false, composer: false),
              let frame = window.frame else { throw ChatAccessError.noWindow }
        var panes = [ChatPane: Scan]()
        let candidates = host == .kiro ? Kiro.panes(in: root, frame: { elements[$0]?.frame }) : parser.panes(in: root)
        for candidate in candidates {
            guard let region = elements[candidate.viewport], let area = region.frame,
                  area.width > 1, area.height > 1, frame.intersects(area) else { continue }
            let id: ChatPane = host == .devin && panes.isEmpty ? .main : .side(candidate.viewport)
            let pane = Capture(windowOf: self, region: region, pane: id)
            pane.container = elements[candidate.container]
            pane.gutterControls = candidate.gutterControls.compactMap { elements[$0] }
            pane.pinnedAbove = candidate.pinnedAbove.compactMapValues { elements[$0] }
            pane.stickyMessageIDs = candidate.stickyPrompts
            pane.speakerLabels = candidate.speakerLabels.compactMapValues { elements[$0] }
            pane.timelineRail = candidate.timelineRail.flatMap { elements[$0] }.map(TimelineRail.init)
            // Some hosts expose only the button, others a full-width overlay.
            if let overlay = candidate.jumpOverlay.flatMap({ elements[$0] }) {
                pane.jumpControl = overlay.value("AXRole") as? String == "AXButton" ? overlay
                    : (overlay.value("AXChildren") as? [AXUIElement])?.first { $0.value("AXRole") as? String == "AXButton" }
            }
            pane.header = candidate.header.flatMap { elements[$0] }
            pane.topInset = candidate.topInset
            pane.footer = candidate.footer.flatMap { elements[$0] }
            pane.column = candidate.column.flatMap { elements[$0] }
            pane.editors = candidate.editors.compactMap { elements[$0] }
            var turns = candidate.turns
            for index in turns.indices {
                turns[index].content = try turns[index].content.compactMap { body in
                    guard let element = elements[body.id] else { return nil }
                    let clip = candidate.clips[body.id].flatMap { elements[$0] }
                    return try pane.read(element, depth: 0, inThread: true, inFooter: false,
                                         clamped: host == .devin && clip != nil, clipContainers: clip.map { [$0] } ?? [],
                                         pinnedAbove: candidate.pinnedAboveBody[body.id].flatMap { elements[$0] })
                }
            }
            if host == .t3Code {
                turns = T3Code.ordered(turns, rowTop: { elements[$0]?.frame?.minY }) { id in
                    guard let source = pane.sources[id], !source.text.isEmpty else { return nil }
                    let range = (source.text as NSString).rangeOfComposedCharacterSequence(at: 0)
                    guard let box = source.bounds(range), box.height > 1 else { return nil }
                    return box.minY
                }
            }
            let transcript = parser.transcript(turns, streaming: candidate.streaming, pane: id)
            pane.orderedPassages = transcript.passages
            var scan = Scan(capture: pane, transcript: transcript)
            if host == .t3Code {
                let last = transcript.passages.last?.message.id
                scan.t3ReplyCompleted = last != turns.last?.id || last.map(candidate.completedReplies.contains) == true
            }
            panes[id] = scan
        }
        return panes
    }

    /// Fetch only structural keys outside a timeline. Within it, descend
    /// into the exact prompt or Markdown body for each supported row.
    func openCodePanes() throws -> [ChatPane: Scan] {
        struct Viewport {
            let element: AXUIElement
            let sessionID: String
        }
        struct Session {
            let container: AXUIElement
            var header: AXUIElement?
            var composer: AXUIElement?
            var jumpControl: AXUIElement?
            var region: Viewport?
            var document: AXUIElement?
        }
        var sessions = [Session]()
        func locate(_ element: AXUIElement, depth: Int, session: Int?, scroll: Viewport?) throws {
            guard let (node, children) = try metadata(element, depth: depth),
                  node.role == "AXWindow" || node.role == "AXGroup" || node.role == "AXScrollArea",
                  !node.excluded || node.subrole == "AXTabPanel" && node.identifier == "panel-body" else { return }
            var owner = session
            var viewport = scroll
            if node.identifier == "session" {
                owner = sessions.count
                sessions.append(Session(container: element))
                viewport = nil
            } else if let owner {
                if node.identifier == "jump-rise" {
                    sessions[owner].jumpControl = element
                    return
                }
                if node.identifier == "session-header-overlay" {
                    sessions[owner].header = element
                    return
                }
                if node.subrole == "AXLandmarkForm", node.identifier == "composer" || node.identifier.hasSuffix("-composer") {
                    sessions[owner].composer = element
                    return
                }
                if node.subrole == "AXLandmarkRegion", node.identifier.hasPrefix("scroll-"),
                   node.identifier != "scroll-" {
                    viewport = Viewport(element: element, sessionID: "\(pid):\(node.identifier)")
                }
                if node.subrole == "AXDocument" {
                    if node.identifier == "timeline", let viewport {
                        sessions[owner].region = viewport
                        sessions[owner].document = element
                    }
                    return
                }
            }
            for child in children { try locate(child, depth: depth + 1, session: owner, scroll: viewport) }
        }
        try locate(window, depth: 0, session: nil, scroll: nil)
        guard let frame = window.frame else { throw ChatAccessError.noWindow }
        var panes = [ChatPane: Scan]()
        for session in sessions {
            guard let region = session.region, let document = session.document,
                  let area = region.element.frame, area.width > 1, area.height > 1, frame.intersects(area),
                  let (info, rows) = try metadata(document, depth: 0) else { continue }
            let id: ChatPane = panes.isEmpty ? .main : .side(info.id)
            let pane = Capture(windowOf: self, region: region.element, pane: id)
            pane.sessionID = region.sessionID
            pane.container = session.container
            pane.header = session.header
            pane.footer = session.composer
            pane.selectionRoot = document
            pane.jumpControl = session.jumpControl
            let streaming = try session.composer.map { try pane.inspectComposer($0, depth: 0) } ?? false
            pane.sessionIsGenerating = streaming
            var timeline = info
            func outline(_ element: AXUIElement, depth: Int, row: OpenCode.Row?) throws -> Node? {
                guard let (info, children) = try pane.metadata(element, depth: depth),
                      !info.excluded, !info.isControl, !info.isLink,
                      let row = row ?? OpenCode.Row(info) else { return nil }
                if pane.column == nil { pane.column = element }
                if info.identifier == row.body {
                    return try pane.read(element, depth: depth, inThread: true, inFooter: false)
                }
                guard info.role == "AXGroup", info.identifier != "prompt-footer" else { return nil }
                var node = info
                node.children = try children.compactMap { try outline($0, depth: depth + 1, row: row) }
                return node
            }
            timeline.children = try rows.compactMap { try outline($0, depth: 1, row: nil) }
            let transcript = Transcript(turns: OpenCode.turns(in: timeline, sessionID: region.sessionID),
                                        streaming: streaming, pane: id)
            pane.orderedPassages = transcript.passages
            panes[id] = Scan(capture: pane, transcript: transcript)
        }
        return panes
    }

    /// Two phases keep AXValue queries confined to approved message bodies.
    /// The outline contains roles, classes and speaker/stop metadata only.
    func claudePanes() throws -> [ChatPane: Scan] {
        var elements = [String: AXUIElement]()
        func outline(_ element: AXUIElement, depth: Int, inWeb: Bool) throws -> Node? {
            guard let (info, children) = try metadata(element, depth: depth) else { return nil }
            var node = info
            let web = node.role == "AXWebArea"
            if web {
                guard !inWeb else { return nil }
            } else if Claude.isInput(node) {
                elements[node.id] = element
                return node
            } else if node.role == "AXButton" {
                guard inWeb, Claude.isStopButton(element.value("AXDescription") as? String ?? "") else { return nil }
                node.text = "Stop"
                return node
            } else if Claude.excluded(node) || node.isLink || node.role == "AXStaticText" {
                return nil
            }
            elements[node.id] = element
            if Claude.isSpeaker(node) {
                let title = element.value("AXTitle") as? String ?? ""
                node.text = String(title.prefix { $0 != ":" })
            } else if Claude.body(node) == nil {
                for child in children {
                    if let item = try outline(child, depth: depth + 1, inWeb: web || inWeb) {
                        node.children.append(item)
                    }
                }
            }
            return node
        }
        guard let root = try outline(window, depth: 0, inWeb: false), let frame = window.frame else {
            throw ChatAccessError.noWindow
        }
        var panes = [ChatPane: Scan]()
        for candidate in Claude.panes(in: root) {
            guard let region = elements[candidate.viewport], let area = region.frame,
                  area.width > 1, area.height > 1, frame.intersects(area) else { continue }
            let id: ChatPane = candidate.primary ? .main : .side(candidate.viewport)
            let pane = Capture(windowOf: self, region: region, pane: id)
            pane.container = elements[candidate.container]
            pane.header = candidate.header.flatMap { elements[$0] }
            pane.footer = candidate.footer.flatMap { elements[$0] }
            pane.column = candidate.turns.first.flatMap { elements[$0.id] }
            pane.editors = candidate.editors.compactMap { elements[$0] }
            var turns = candidate.turns
            for index in turns.indices {
                turns[index].content = try turns[index].content.compactMap { body in
                    guard let element = elements[body.id] else { return nil }
                    return try pane.read(element, depth: 0, inThread: true, inFooter: false)
                }
            }
            let transcript = Claude.transcript(turns, streaming: candidate.streaming, pane: id)
            pane.orderedPassages = transcript.passages
            panes[id] = Scan(capture: pane, transcript: transcript)
        }
        return panes
    }

    /// Discover each panel using metadata only. The scroll view, composer
    /// and focus ancestor must all belong to the same container.
    func antigravityPanes() throws -> [ChatPane: Scan] {
        struct Candidate {
            let kind: Antigravity.Column
            let container: AXUIElement
            var viewport: (id: String, element: AXUIElement)?
            var column: AXUIElement?
            var composer: AXUIElement?
        }
        var candidates = [Candidate]()
        func locate(_ element: AXUIElement, depth: Int, pane: Int?, inSheet: Bool) throws {
            guard let (node, children) = try metadata(element, depth: depth),
                  !node.excluded, !node.isControl, !node.isLink,
                  node.classes.isDisjoint(with: ["hidden", "invisible", "group/embed"]),
                  node.role != "AXWebArea" || !inSheet else { return }
            let sheet = inSheet || node.classes.contains("agy-sheet")
            var index = pane
            if sheet, let kind = Antigravity.Column(container: node) {
                index = candidates.count
                candidates.append(Candidate(kind: kind, container: element))
            }
            if let index {
                if let kind = Antigravity.Column(viewport: node) {
                    if candidates[index].kind == kind {
                        candidates[index].viewport = (node.id, element)
                        candidates[index].column = children.first
                    }
                    return
                }
                if node.classes.contains("surface-composer") {
                    candidates[index].composer = element
                    return
                }
            }
            for child in children { try locate(child, depth: depth + 1, pane: index, inSheet: sheet) }
        }

        try locate(window, depth: 0, pane: nil, inSheet: false)
        guard let frame = window.frame else { throw ChatAccessError.noWindow }
        var panes = [ChatPane: Scan]()
        var columns: [(x: CGFloat, capture: Capture)] = []
        for candidate in candidates {
            guard let viewport = candidate.viewport, let area = viewport.element.frame,
                  area.width > 1, area.height > 1, frame.intersects(area),
                  let id = candidate.kind.pane(viewportID: viewport.id, hasComposer: candidate.composer != nil,
                                               hasPrimary: panes[.main] != nil) else { continue }
            let pane = Capture(windowOf: self, region: viewport.element, pane: id)
            pane.container = candidate.container
            pane.column = candidate.column
            let streaming = try candidate.composer.map { try pane.inspectComposer($0, depth: 0) } ?? false
            guard let root = try pane.read(viewport.element, depth: 0, inThread: true, inFooter: false) else {
                throw ChatAccessError.busy
            }
            // An empty chat still owns focus. Otherwise a command from
            // its composer could start reading a different conversation.
            let transcript = Antigravity.transcript(in: root, streaming: streaming, pane: id)
            panes[id] = Scan(capture: pane, transcript: transcript)
            columns.append((area.minX, pane))
        }
        columns.sort { $0.x < $1.x }
        for (left, right) in zip(columns, columns.dropFirst()) {
            left.capture.neighbors = [right.capture.region].compactMap { $0 }
        }
        return panes
    }

    /// Discover visible Hermes chat and group-chat panes using metadata only.
    /// Hidden tabs (`invisible`) stay excluded. Each surface owns its scroll
    /// container, focus ancestor and composer (for editor exclusion, clipping
    /// and streaming Stop detection).
    func hermesPanes() throws -> [ChatPane: Scan] {
        struct Candidate {
            let kind: Hermes.Kind
            let container: AXUIElement
            var viewport: (id: String, element: AXUIElement)?
            var column: AXUIElement?
            var composer: AXUIElement?
            var footer: AXUIElement?
        }
        var candidates = [Candidate]()
        func locate(_ element: AXUIElement, depth: Int, pane: Int?, inWebArea: Bool) throws {
            guard let (node, children) = try metadata(element, depth: depth),
                  !node.excluded, !node.isControl, !node.isLink,
                  node.classes.isDisjoint(with: ["hidden", "invisible"]),
                  node.role != "AXWebArea" || !inWebArea else { return }
            let web = inWebArea || node.role == "AXWebArea"
            var index = pane
            if web {
                if Hermes.isChatSurface(node) {
                    index = candidates.count
                    candidates.append(Candidate(kind: .chat, container: element))
                } else if index.map({ candidates[$0].kind == .room }) ?? true, Hermes.isRoomSurface(node) {
                    index = candidates.count
                    candidates.append(Candidate(kind: .room, container: element))
                }
            }
            if let index {
                if let kind = Hermes.viewportKind(node), candidates[index].kind == kind {
                    if let content = try hermesContent(in: children, kind: kind, depth: depth + 1) {
                        candidates[index].viewport = (node.id, element)
                        candidates[index].column = content
                    }
                    return
                }
                if candidates[index].kind == .chat, Hermes.isComposerDock(node) {
                    candidates[index].composer = element
                    if Hermes.isDockedComposer(node) {
                        candidates[index].footer = try hermesComposerRoot(in: element, node: node,
                                                                          children: children, depth: depth,
                                                                          remaining: 6) ?? element
                    }
                    return
                }
            }
            for child in children { try locate(child, depth: depth + 1, pane: index, inWebArea: web) }
        }

        try locate(window, depth: 0, pane: nil, inWebArea: false)
        guard let frame = window.frame else { throw ChatAccessError.noWindow }
        var visible: [(area: CGRect, candidate: Candidate)] = []
        for candidate in candidates {
            guard let viewport = candidate.viewport, let area = viewport.element.frame,
                  area.width > 1, area.height > 1, frame.intersects(area) else { continue }
            visible.append((area, candidate))
        }
        visible.sort {
            abs($0.area.minX - $1.area.minX) > 1 ? $0.area.minX < $1.area.minX : $0.area.minY < $1.area.minY
        }
        var panes = [ChatPane: Scan]()
        var ordered: [(area: CGRect, capture: Capture)] = []
        for (index, item) in visible.enumerated() {
            let candidate = item.candidate
            guard let viewport = candidate.viewport else { continue }
            let id: ChatPane = index == 0 ? .main : .side(viewport.id)
            let pane = Capture(windowOf: self, region: viewport.element, pane: id)
            pane.container = candidate.container
            pane.column = candidate.column
            pane.footer = candidate.footer
            let streaming: Bool
            if let composer = candidate.composer {
                streaming = try pane.inspectHermesComposer(composer, depth: 0)
            } else if candidate.kind == .room {
                streaming = try pane.inspectHermesComposer(candidate.container, depth: 0, skip: viewport.element)
            } else {
                streaming = false
            }
            guard let root = try pane.read(viewport.element, depth: 0, inThread: true, inFooter: false) else {
                throw ChatAccessError.busy
            }
            let parsed = Hermes.transcript(in: root, streaming: streaming, pane: id)
            pane.orderedPassages = parsed.transcript.passages
            pane.stickyMessageIDs = parsed.stickyIDs
            panes[id] = Scan(capture: pane, transcript: parsed.transcript)
            ordered.append((item.area, pane))
        }
        for (index, item) in ordered.enumerated() {
            item.capture.neighbors = ordered[(index + 1)...].compactMap { $0.capture.region }
        }
        return panes
    }

    private func hermesContent(in children: [AXUIElement], kind: Hermes.Kind, depth: Int) throws -> AXUIElement? {
        for child in children {
            guard let (node, _) = try metadata(child, depth: depth) else { continue }
            let matches = kind == .chat ? Hermes.isThreadContent(node) : Hermes.isRoomColumn(node)
            if matches { return child }
        }
        return nil
    }

    private func hermesComposerRoot(in element: AXUIElement, node: Node, children: [AXUIElement],
                                    depth: Int, remaining: Int) throws -> AXUIElement? {
        if Hermes.isComposerRoot(node) { return element }
        guard remaining > 0 else { return nil }
        for child in children {
            guard let (info, grandchildren) = try metadata(child, depth: depth + 1),
                  info.classes.isDisjoint(with: ["hidden", "invisible"]) else { continue }
            if let found = try hermesComposerRoot(in: child, node: info, children: grandchildren,
                                                  depth: depth + 1, remaining: remaining - 1) {
                return found
            }
        }
        return nil
    }

    private func inspectHermesComposer(_ element: AXUIElement, depth: Int,
                                       skip: AXUIElement? = nil) throws -> Bool {
        if let skip, CFEqual(element, skip) { return false }
        guard let (node, children) = try metadata(element, depth: depth) else { return false }
        guard node.classes.isDisjoint(with: ["hidden", "invisible"]) else { return false }
        if node.isEditor { editors.append(element); return false }
        if node.role == "AXButton" {
            if node.classes.contains("portal-composer-stop") { return true }
            return ["AXDescription", "AXTitle"].contains {
                Hermes.isStopButton(element.value($0) as? String ?? "")
            }
        }
        guard node.role == "AXGroup" || node.role == "AXForm" || node.role == "AXToolbar" else { return false }
        var streaming = false
        for child in children where try inspectHermesComposer(child, depth: depth + 1, skip: skip) {
            streaming = true
        }
        return streaming
    }

    /// The composer lives outside the scroll view. Keep only its editor
    /// handles for selection exclusion and the state of its Stop control.
    func inspectComposer(_ element: AXUIElement, depth: Int) throws -> Bool {
        guard let (node, children) = try metadata(element, depth: depth) else { return false }
        if node.isEditor { editors.append(element); return false }
        if node.role == "AXButton" {
            if host == .openCode { return node.identifier == "submit" && element.value("AXTitle") as? String == "Stop" }
            return ["AXDescription", "AXTitle"].contains {
                Antigravity.isStopButton(element.value($0) as? String ?? "")
            }
        }
        guard node.role == "AXGroup" else { return false }
        var streaming = false
        for child in children where try inspectComposer(child, depth: depth + 1) { streaming = true }
        return streaming
    }
}

private extension Capture {
    /// Traverse only workspace group metadata until the native chat controls
    /// identify a transcript. Never descend into source, navigator or prompt text.
    func xcodePanes(previous: inout [ChatPane: [Transcript.Blocks]]) throws -> [ChatPane: Scan] {
        var replies = [ChatPane: [Transcript.Blocks]]()
        var panes = [ChatPane: Scan]()
        func locate(_ element: AXUIElement, depth: Int, inEditor: Bool) throws {
            guard let (info, children) = try metadata(element, depth: depth),
                  ["AXWindow", "AXGroup", "AXSplitGroup"].contains(info.role) else { return }
            var node = info
            if inEditor, node.subrole == "AXHostingView" {
                var elements = [String: AXUIElement]()
                for child in children {
                    guard let (childInfo, contents) = try metadata(child, depth: depth + 1) else { continue }
                    var control = childInfo
                    elements[control.id] = child
                    if control.role == "AXScrollArea" {
                        for item in contents {
                            guard let (info, _) = try metadata(item, depth: depth + 2) else { continue }
                            elements[info.id] = item
                            control.children.append(info)
                        }
                    }
                    node.children.append(control)
                }
                guard let chat = XcodeChat.pane(in: node), let region = elements[chat.viewport.id],
                      let list = elements[chat.list.id], let box = region.frame, window.frame?.intersects(box) == true,
                      let (_, rows) = try metadata(list, depth: depth + 2) else { return }
                let id = ChatPane.side(chat.list.id)
                let pane = Capture(windowOf: self, region: region, pane: id)
                pane.column = list
                pane.jumpControl = chat.jumpID.flatMap { elements[$0] }
                pane.container = element
                pane.transcriptContent = list
                let parts = try rows.compactMap { try pane.xcodePart($0, streaming: chat.streaming) }
                pane.sessionID = chat.list.id
                pane.sessionIsGenerating = chat.streaming
                let turns = XcodeChat.turns(parts, continuing: previous[id] ?? [])
                replies[id] = turns.filter { $0.role == .assistant }
                let transcript = Transcript(turns: turns, streaming: chat.streaming, pane: id)
                pane.orderedPassages = transcript.passages
                panes[id] = Scan(capture: pane, transcript: transcript)
                return
            }
            for child in children {
                try locate(child, depth: depth + 1, inEditor: inEditor || node.identifier == "editor context")
            }
        }
        try locate(window, depth: 0, inEditor: false)
        previous = replies
        return panes
    }

    private func xcodePart(_ element: AXUIElement, streaming: Bool) throws -> (ChatRole, Node)? {
        guard let (info, _) = try metadata(element, depth: 0) else { return nil }
        switch info.role {
        case "AXStaticText":
            var actions: CFArray?
            guard AXUIElementCopyActionNames(element, &actions) == .success,
                  let role = XcodeChat.speaker(actions: actions as? [String] ?? []) else { return nil }
            if let text = xcodeText(element, node: info) { return (role, text) }
            return streaming && element.value("AXNumberOfCharacters") != nil ? (role, info) : nil
        case "AXButton":
            guard let label = element.value("AXAttributedDescription") as? NSAttributedString,
                  XcodeChat.isCodeCard(label),
                  let source = Source(element, useMarker: false, clamped: false, labelAttribute: "AXDescription"),
                  label.string.utf16.elementsEqual(source.text.utf16) else { return nil }
            sources[info.id] = source
            return (.assistant, Node(id: info.id, role: "AXStaticText", subrole: "AXCodeStyleGroup", text: source.text))
        case "AXScrollArea":
            guard let tree = try xcodeTableNode(element, scroll: element, depth: 0),
                  let table = XcodeTable.normalize(tree) else { return nil }
            return (.assistant, table)
        default: return nil
        }
    }

    private func xcodeTableNode(_ element: AXUIElement, scroll: AXUIElement, depth: Int) throws -> Node? {
        guard let (info, children) = try metadata(element, depth: depth) else { return nil }
        var node = info
        if node.role == "AXStaticText" { return xcodeText(element, node: node, clippedBy: [scroll]) }
        if node.subrole == "AXSortButton" {
            if let source = Source(element, useMarker: false, clamped: false, labelAttribute: "AXTitle") {
                node.text = source.text
                sources[node.id] = source
            }
            return node
        }
        guard ["AXScrollArea", "AXOutline", "AXRow", "AXCell", "AXGroup"].contains(node.role) else { return nil }
        node.children = try children.compactMap { try xcodeTableNode($0, scroll: scroll, depth: depth + 1) }
        return node
    }

    private func xcodeText(_ element: AXUIElement, node: Node, clippedBy: [AXUIElement] = []) -> Node? {
        guard let count = element.value("AXNumberOfCharacters") as? Int, count > 0,
              let source = Source(element, useMarker: false, clamped: false, clipContainers: clippedBy),
              source.text.utf16.count == count else { return nil }
        var text = node
        text.text = source.text
        var range = CFRange(location: 0, length: count)
        if let input = AXValueCreate(.cfRange, &range),
           let styled = element.parameter("AXAttributedStringForRange", input) as? NSAttributedString,
           styled.string.utf16.elementsEqual(source.text.utf16) {
            text.inlineLinks = XcodeChat.links(in: styled)
            if !text.inlineLinks.isEmpty { inlineLinks[node.id] = text.inlineLinks }
        }
        sources[node.id] = source
        return text
    }

    /// The native text view owns its selection. Never search for the same
    /// string in another answer or ask the editor for its selected text.
    private func xcodeSelection(in transcript: Transcript) -> Passage? {
        for passage in transcript.passages {
            for run in passage.runs {
                guard let source = sources[run.sourceID], source.labelAttribute == nil,
                      let value = source.element.value("AXSelectedTextRange"),
                      CFGetTypeID(value) == AXValueGetTypeID() else { continue }
                var range = CFRange()
                guard AXValueGetValue(value as! AXValue, .cfRange, &range),
                      range.location >= 0, range.length > 0, range.location <= run.range.length - range.length,
                      source.currentText != nil else { continue }
                return passage.selected(range: NSRange(location: run.messageOffset(for: range.location), length: range.length))
            }
        }
        return nil
    }
}
