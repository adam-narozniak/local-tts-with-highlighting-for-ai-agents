import AppKit
import ChatGPTAccess

/// Track movement only while the current conversation is in front. Scroll
/// gestures over our nonactivating Play panels still belong to its host.
@MainActor
final class ScrollTracking {
    private var global: Any?
    private var local: Any?
    private var viewport: CGRect?
    private var target: ChatTarget?
    private var anchors: [String: CGRect] = [:]
    private var onFrame: (() -> Void)?
    private var link: CADisplayLink?
    private var pendingSample: Task<Void, Never>?
    private var lineScrolling = false
    private var draggingScrollbar = false
    private var bounce = BottomBounce()
    private var trackingUntil = ContinuousClock.now
    // An idle read can span an entire gesture. Checking isTracking alone
    // would let that read put the old controls back after scrolling ends.
    private(set) var gesture = 0
    // Let the regular monitor resume even if the display was unplugged
    // and no final display callback arrives.
    var isTracking: Bool {
        link != nil && (.now < trackingUntil || (draggingScrollbar && NSEvent.pressedMouseButtons & 1 != 0))
    }

    var phase: ScrollPhase {
        guard isTracking, let link else { return .idle }
        if lineScrolling {
            return .wheel(timestamp: link.timestamp, interval: link.targetTimestamp - link.timestamp)
        }
        let offset = bounce.offset(at: CACurrentMediaTime())
        return offset == 0 ? .direct : .bounce(offsetY: offset)
    }

    func track(_ viewport: CGRect, anchors: [String: CGRect] = [:], pointsToBottom: CGFloat? = nil,
               target: ChatTarget? = nil,
               onFrame: @escaping () -> Void) {
        let moved = self.viewport != viewport
        if moved { bounce = BottomBounce() }
        bounce.measure(pointsToBottom: pointsToBottom)
        // Keyboard navigation, Follow and a growing reply can scroll
        // without wheel events. Switch from idle polling to display frames
        // as soon as the same message moves inside a stationary window.
        let rowsMoved = !moved && anchors.contains { id, row in
            guard let previous = self.anchors[id] else { return false }
            return abs(previous.minY - row.minY) > 1
        }
        self.viewport = viewport
        self.target = target
        self.anchors = anchors
        self.onFrame = onFrame
        if !isTracking {
            stopFrames()
            if rowsMoved { didScroll() }
        } else if moved {
            startFrames(in: viewport)
        } else if !lineScrolling && (rowsMoved || bounce.offset(at: CACurrentMediaTime()) != 0) {
            // A held stretch and the return after release can each outlast
            // the normal wheel timeout, even when no buttons are visible.
            trackingUntil = .now + .milliseconds(250)
        }
        if global == nil { install() }
    }

    private func install() {
        global = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDragged]) { [weak self] event in
            // The local path already accounted for a forwarded notch.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.forwardedTag else { return }
            self?.observe(event)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let panel = event.window, panel.contentView is MessageButton, let self,
                  let host = self.frontmostHost, let original = event.cgEvent, let viewport = self.viewport,
                  viewport.contains(original.location) else { return event }
            guard let wheel = Self.forwardedWheel(original, below: panel, owner: host.pid) else { return nil }
            // Posting globally would hit the button again or move the pointer
            // if the event were shifted to clear it.
            wheel.postToPid(host.pid)
            self.wheel(event)
            return nil
        }
    }

    private static let forwardedTag: Int64 = 0x545453

    /// Only the chat window immediately under this button can receive its scroll.
    static func forwardedWheel(_ original: CGEvent, below panel: NSWindow, owner: pid_t) -> CGEvent? {
        let number = NSWindow.windowNumber(at: original.unflippedLocation,
                                           belowWindowWithWindowNumber: panel.windowNumber)
        guard let id = CGWindowID(exactly: number), id != kCGNullWindowID,
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              let info = windows.first, info[kCGWindowOwnerPID as String] as? pid_t == owner,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(original.location) else { return nil }
        return forwardedWheel(original, toWindow: number, origin: frame.origin)
    }

    /// A fresh Quartz wheel has no destination window. Seed the window number
    /// through AppKit, then change the type before sending. Only a wheel is sent.
    /// With a foreign window, AppKit interprets the location as screen coordinates
    /// here, but the receiving app reads it relative to its top-left corner.
    static func forwardedWheel(_ original: CGEvent, toWindow number: Int, origin: CGPoint) -> CGEvent? {
        guard original.getIntegerValueField(.eventSourceUserData) != forwardedTag else { return nil }
        let point = original.unflippedLocation
        let location = CGPoint(x: point.x - origin.x, y: point.y + origin.y)
        guard let wheel = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                                             timestamp: 0, windowNumber: number, context: nil,
                                             eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent else { return nil }
        wheel.type = .scrollWheel
        // Raw and accelerated deltas can be fractional even when the point
        // delta is an integer. Also preserve zero-motion phase transitions.
        for field: CGEventField in [
            .scrollWheelEventIsContinuous, .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
            .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
            .scrollWheelEventRawDeltaAxis1, .scrollWheelEventRawDeltaAxis2,
            .scrollWheelEventAcceleratedDeltaAxis1, .scrollWheelEventAcceleratedDeltaAxis2,
            .scrollWheelEventScrollCount, .scrollWheelEventScrollPhase,
            .scrollWheelEventMomentumPhase, .scrollWheelEventMomentumOptionPhase
        ] {
            wheel.setDoubleValueField(field, value: original.getDoubleValueField(field))
        }
        wheel.flags = original.flags
        wheel.timestamp = original.timestamp
        wheel.setIntegerValueField(.eventSourceUserData, value: forwardedTag)
        return wheel
    }

    private var frontmostHost: ChatTarget? {
        guard let target, target == ChatTarget.frontmost else { return nil }
        return target
    }

    private func observe(_ event: NSEvent) {
        guard let viewport, let point = event.cgEvent?.location else { return }
        let ending = event.type == .scrollWheel && !event.phase.intersection([.ended, .cancelled]).isEmpty
        guard viewport.contains(point) || (ending && isTracking), frontmostHost != nil else { return }
        if event.type == .scrollWheel {
            wheel(event)
        } else {
            guard point.x >= viewport.maxX - 18 else { return }
            bounce = BottomBounce()
            didScroll(dragging: true)
        }
    }

    func wheel(_ event: NSEvent) {
        let precise = event.hasPreciseScrollingDeltas && (!event.phase.isEmpty || !event.momentumPhase.isEmpty)
        // A gesture can start and end with zero-displacement events.
        guard event.scrollingDeltaY != 0 || (precise && (event.phase.contains(.began) || isTracking)) else { return }
        if precise {
            bounce.observe(deltaY: event.scrollingDeltaY, phase: event.phase,
                           momentum: event.momentumPhase, time: event.timestamp)
        } else {
            bounce = BottomBounce()
        }
        didScroll(lines: !event.hasPreciseScrollingDeltas)
    }

    // Sample immediately on the first event, then once per display frame.
    // Wheel and momentum events extend the same session.
    func didScroll(lines: Bool = false, dragging: Bool = false) {
        guard let viewport else { return }
        let starting = !isTracking
        lineScrolling = lines
        draggingScrollbar = dragging
        trackingUntil = .now + .milliseconds(250)
        guard starting else { return }
        gesture += 1
        startFrames(in: viewport)
        onFrame?()
    }

    private func startFrames(in viewport: CGRect) {
        stopFrames()
        link = ChatOverlays.screen(for: viewport)?.displayLink(target: self, selector: #selector(frame(_:)))
        link?.add(to: .main, forMode: .common)
    }

    // At the start of a refresh, Chromium often still exposes the previous
    // text position. Sample an animated wheel scroll around mid-frame.
    // Smooth pixel input can arrive two thirds of the way through that
    // same refresh. Read just after it, reserving 4 ms for AX and drawing.
    nonisolated static func sampleTime(timestamp: CFTimeInterval,
                                       targetTimestamp: CFTimeInterval, lines: Bool = false) -> CFTimeInterval {
        let interval = targetTimestamp - timestamp
        return max(timestamp, targetTimestamp - max(lines ? interval / 2 : interval / 4, 0.004))
    }

    @objc private func frame(_ sender: CADisplayLink) {
        guard sender === link else { return }
        pendingSample?.cancel()
        let sample = Self.sampleTime(timestamp: sender.timestamp, targetTimestamp: sender.targetTimestamp,
                                     lines: lineScrolling)
        if !isTracking || sample <= CACurrentMediaTime() {
            deliverFrame()
            return
        }
        pendingSample = Task { [weak self] in
            let delay = sample - CACurrentMediaTime()
            if delay > 0 { try? await Task.sleep(for: .seconds(delay), tolerance: .zero) }
            guard !Task.isCancelled else { return }
            self?.deliverFrame()
        }
    }

    private func deliverFrame() {
        pendingSample = nil
        if !isTracking { stopFrames() }
        // The last sample restores settled layout, hover and follow behavior.
        onFrame?()
    }

    private func stopFrames() {
        pendingSample?.cancel()
        pendingSample = nil
        link?.invalidate()
        link = nil
    }

    func stop() {
        stopFrames()
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        viewport = nil
        target = nil
        anchors = [:]
        bounce = BottomBounce()
        onFrame = nil
    }
}
