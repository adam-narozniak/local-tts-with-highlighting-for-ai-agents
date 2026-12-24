import AppKit
import ApplicationServices

public enum ChatAccessError: LocalizedError {
    case permission, notRunning, noWindow, busy

    public var errorDescription: String? {
        switch self {
        case .permission: "Allow Accessibility access to read messages."
        case .notRunning: "Open a conversation in ChatGPT or Antigravity."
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
}

private actor Discovery {
    func scan(_ target: ChatTarget, includeSelection: Bool) throws
        -> sending (panes: [ChatPane: Scan], focused: ChatPane?) {
        guard ChatReader.isTrusted else { throw ChatAccessError.permission }
        guard ChatTarget(NSRunningApplication(processIdentifier: target.pid)) == target else {
            throw ChatAccessError.notRunning
        }
        let next = try Capture(target: target)
        var panes = try next.discover()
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

    func apply(_ scan: Scan) -> ChatSnapshot {
        let next = scan.capture, transcript = scan.transcript, selection = scan.selection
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
        return ChatSnapshot(messages: messages, selection: selection?.message, isStreaming: transcript.isStreaming)
    }

    // At most one map per message and scan. Scrolling and cursor samples
    // reuse it without hashing or comparing the entire transcript each frame.
    func geometry(for message: ChatMessage) -> Passage? {
        if let origin = message.origin, let cached = playback[message.id], cached.message.origin === origin {
            return cached
        }
        guard let result = passages[message.id]?.geometry(for: message) else { return nil }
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
        return alignment.present(measured, spoken: spoken, scroll: scroll)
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
        let layout = MessageAnchors(viewport: sample.viewport, column: sample.capture.column?.frame)
        let rows = firstLines(messages, in: sample, layout: layout, checkMovement: checkMovement)
        guard sample.capture.canAnchorLastLine else { return rows }
        // A ChatGPT side tab can open at the end of a long reply.
        return layout.includingClippedTurn(rows, messages: messages, first: { message in
            guard let run = self.passages[message.id]?.runs.first else { return nil }
            return sample.frame(run.sourceID)
        }, last: { message in
            guard let passage = self.passages[message.id], passage.contains(message),
                  let run = passage.runs.last, run.range.length > 0,
                  let source = sample.capture.sources[run.sourceID] else { return nil }
            let end = run.sourceStart + run.range.length
            let range = (source.text as NSString).rangeOfComposedCharacterSequence(at: end - 1)
            return source.element.bounds(range)
        })
    }

    private func firstLines(_ messages: [ChatMessage], in sample: Sample, layout: MessageAnchors,
                            checkMovement: Bool) -> [String: CGRect] {
        if !sample.capture.allowsProjection {
            let passages = passages
            let rows = scrollingButtons.positions(in: messages, layout: layout) { message in
                guard let passage = passages[message.id], passage.contains(message),
                      let run = passage.runs.first, let source = sample.capture.sources[run.sourceID],
                      let first = source.text.utf16.dropFirst(run.sourceStart).first else { return nil }
                let length = UTF16.isLeadSurrogate(first) ? 2 : 1
                let range = NSRange(location: run.sourceStart, length: length)
                guard let box = source.element.bounds(range) else { return nil }
                if checkMovement && sample.glyphReference == nil {
                    sample.glyphReference = (source.element, range, box)
                }
                return box
            }
            if let rows { return rows }
        }
        return layout.visible(in: messages) { message in
            guard let passage = passages[message.id], passage.contains(message),
                  let first = passage.runs.first else { return nil }
            return sample.frame(first.sourceID)
        }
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
            guard let source = sample.capture.sources[id], !source.clamped, sample.text(id) != nil else { return nil }
            return source.element.bounds(range)
        }
        if case .positioned(let word, let sentence) = result, !word.isEmpty,
           !spoken.follow || word.contains(where: { WordGeometry.visiblePart(of: $0, in: viewport) != nil }) {
            return OverlayLayout(viewport: viewport, anchors: anchors, word: word, sentence: sentence)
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
            guard let match = word(at: point, in: messages, hit: hit, sample: sample) else { return nil }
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
        let candidates = sourceID != nil ? messages[...] : MessageAnchors.candidates(at: point.y, in: messages) {
            passages[$0.id]?.runs.first.flatMap { sample.frame($0.sourceID) }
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
                let visible = frame.intersection(sample.viewport)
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
                      let element = sample.capture.sources[run.sourceID]?.element else { continue }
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
            if let rendered = source.render(current, range: local, frame: frame, viewport: sample.viewport) {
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
                    let segments = WordGeometry.rectangles(in: current, range: local, frame: full.frame,
                                                          previous: full.previous, native: nil, code: run.isCode,
                                                          leadingIcon: source.leadingIcon)
                    rects += segments.compactMap { WordGeometry.visiblePart(of: $0, in: sample.viewport) }
                }
                clipped = full.map { !sample.viewport.contains($0.frame) } ?? true
            } else {
                // During Chromium's initial layout pass no measured glyphs
                // exist yet. Do not mix a guessed line with native positions.
                clipped = !sample.viewport.intersects(frame) || frame.height <= 4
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
        let target = passage.followTarget(at: index, word: source.element.bounds(range),
                                          viewport: viewport, scrollArea: scrollArea,
                                          transcript: capture.chatGPTPassages) { run in
            guard let candidate = self.capture.sources[run.sourceID], !candidate.clamped else { return nil }
            // AXScrollToVisible targets this whole element. Its first
            // character may be close while its center is many lines away.
            return candidate.element.bounds(NSRange(location: 0, length: candidate.text.utf16.count))
        }
        return capture.sources[target.sourceID]?.element ?? source.element
    }

    private var reference: (id: String, frame: CGRect)?
    var glyphReference: (element: AXUIElement, range: NSRange, box: CGRect)?
    var inconsistent = false

    var movedDuringRead: Bool {
        if inconsistent { return true }
        if let glyphReference {
            return glyphReference.element.bounds(glyphReference.range) != glyphReference.box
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
        return source.render(current, range: local, frame: frame, viewport: viewport)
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
        let leadingIcon: Bool
        let clamped: Bool

        init?(_ element: AXUIElement, useMarker: Bool, clamped: Bool) {
            self.clamped = clamped
            guard let value = Self.read(element, useMarker: useMarker) else { return nil }
            self.element = element
            text = value.text
            leadingIcon = value.leadingIcon
            self.useMarker = useMarker
        }

        // Narrow panes can collapse a quoted passage. Chromium continues
        // returning glyphs underneath the expand button and the next paragraph.
        func render(_ text: String, range: NSRange, frame: CGRect, viewport: CGRect) -> RenderedText? {
            RenderedText(in: text, range: range, viewport: clamped ? viewport.intersection(frame) : viewport,
                         bounds: element.bounds)
        }

        // A link button's AXTitle can describe its destination. Its text
        // marker range provides the displayed label, also used for selection.
        private static func read(_ element: AXUIElement, useMarker: Bool) -> (text: String, leadingIcon: Bool)? {
            guard useMarker else { return (element.value("AXValue") as? String).map { ($0, false) } }
            guard let markers = element.parameter("AXTextMarkerRangeForUIElement", element),
                  let raw = element.parameter("AXStringForTextMarkerRange", markers) as? String,
                  let label = Node.visibleLinkLabel(raw) else { return nil }
            return (label, raw.hasPrefix("\u{fffc}"))
        }

        var currentText: String? {
            guard let current = Self.read(element, useMarker: useMarker),
                  current.leadingIcon == leadingIcon, current.text.utf16.starts(with: text.utf16) else { return nil }
            return current.text
        }
    }

    let app: AXUIElement
    let window: AXUIElement
    private(set) var canAnchorLastLine = false
    // Keep the order of this pane's live messages even when Play buttons
    // are hidden. The playback map alone has no neighboring messages.
    private(set) var chatGPTPassages: [Passage] = []
    private var region: AXUIElement?
    private var container: AXUIElement?
    private var rightNeighbor: AXUIElement?
    private(set) var transcriptContent: AXUIElement?
    private(set) var column: AXUIElement?
    private var header: AXUIElement?
    private var footer: AXUIElement?
    private var remainingNodes = 12_000
    private let pid: pid_t
    private let host: ChatApp
    private var legacy: Bool { host == .legacyChatGPT }
    let allowsProjection: Bool
    private var editors: [AXUIElement] = []
    private(set) var sources: [String: Source] = [:]
    var canFollow: Bool { NSRunningApplication.current.isActive || app.value("AXFrontmost") as? Bool == true }

    init(target: ChatTarget) throws {
        pid = target.pid
        host = target.app
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        allowsProjection = target.app == .legacyChatGPT || TextLayoutAccess.enabled(on: app) != true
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
        return Node(id: nodeID(hit, chromeID: hit.value("ChromeAXNodeId")), role: role)
    }

    func viewport() -> CGRect? { visibleArea()?.viewport }

    func visibleArea() -> (viewport: CGRect, scrollArea: CGRect)? {
        guard let current = app.element("AXFocusedWindow") ?? app.element("AXMainWindow"),
              CFEqual(current, window), window.value("AXMinimized") as? Bool != true,
              let frame = window.frame, let regionFrame = region?.frame else { return nil }
        var clipped = regionFrame.intersection(frame)
        if let neighbor = rightNeighbor?.frame {
            clipped = Antigravity.clip(clipped, before: neighbor)
        }
        if let top = header?.frame, top.intersects(clipped) {
            clipped = clipped.divided(atDistance: top.maxY - clipped.minY, from: .minYEdge).remainder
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
        guard let region else { return nil }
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

    func discover() throws -> [ChatPane: Scan] {
        if host == .chatGPT { return try chatGPTPanes() }
        if host == .antigravity { return try antigravityPanes() }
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
                    pane.chatGPTPassages = transcript.passages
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
        let key = chromeID as? String ?? String(CFHash(element))
        return "\(pid):\(key)"
    }

    /// Batch metadata in one IPC round trip. AXValue is queried only on
    /// transcript text leaves, never on a composer or sidebar.
    private func metadata(_ element: AXUIElement, depth: Int) throws -> (Node, [AXUIElement])? {
        guard depth < 96 else { return nil }
        guard remainingNodes > 0, !Task.isCancelled else { throw ChatAccessError.busy }
        remainingNodes -= 1
        let names = ["AXRole", "AXSubrole", "AXDOMClassList", "ChromeAXNodeId", "AXChildren"]
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &result)
        if status == .cannotComplete { throw ChatAccessError.busy }
        guard let attrs = result as? [AnyObject], attrs.count == names.count, let role = attrs[0] as? String else {
            return nil
        }
        let node = Node(id: nodeID(element, chromeID: attrs[3]), role: role, subrole: attrs[1] as? String ?? "",
                        classes: Set(attrs[2] as? [String] ?? []))
        return (node, attrs[4] as? [AXUIElement] ?? [])
    }

    private func read(_ element: AXUIElement, depth: Int, inThread: Bool, inFooter: Bool,
                      clamped: Bool = false) throws -> Node? {
        guard let (info, children) = try metadata(element, depth: depth) else { return nil }
        var node = info
        let role = node.role
        if host == .antigravity && Antigravity.excluded(node) { return nil }
        if node.subrole == "AXLandmarkBanner" { header = element }
        if node.isEditor { editors.append(element) }
        guard !node.excluded else { return nil }
        if host == .chatGPT, inThread, node.role == "AXWebArea" { return nil }
        let nativeScroll = legacy && !inThread && role == "AXScrollArea"
        let active = inThread || nativeScroll
        if active, host != .antigravity, node.isFooter { footer = element }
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
        if node.suppliesText(hasChildren: !children.isEmpty) {
            guard active, !inFooter,
                  let source = Source(element, useMarker: node.isLink, clamped: clamped) else { return nil }
            node.text = source.text
            sources[node.id] = source
        } else if node.isControl && !node.isLink {
            guard host != .antigravity, active, role == "AXButton" else { return nil }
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
            let clamp = clamped || host == .chatGPT && node.classes.contains { $0.hasPrefix("line-clamp-") }
            for child in children {
                if let item = try read(child, depth: depth + 1, inThread: active,
                                       inFooter: inFooter || node.isFooter, clamped: clamp) {
                    node.children.append(item)
                }
            }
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
            left.capture.rightNeighbor = right.capture.region
        }
        return panes
    }

    /// The composer lives outside the scroll view. Keep only its editor
    /// handles for selection exclusion and the state of its Stop control.
    func inspectComposer(_ element: AXUIElement, depth: Int) throws -> Bool {
        guard let (node, children) = try metadata(element, depth: depth) else { return false }
        if node.isEditor { editors.append(element); return false }
        if node.role == "AXButton" {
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
