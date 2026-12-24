import AppKit
import ChatGPTAccess
import JavaRuntimeSupport

/// Chromium replaces the system cursor on each mouseMoved. While the hand
/// is up, handle just those hover notifications that belong to our text.
@MainActor
final class PointingHand {
    var handlesMove: @MainActor (CGPoint) -> Bool = { _ in false }
    private let host: @MainActor () -> ChatTarget?
    private var port: CFMachPort?
    private var previous: NSCursor?
    private var cursorWatch: Task<Void, Never>?
    private var settlingUntil = ContinuousClock.now

    init(host: @escaping @MainActor () -> ChatTarget?) {
        self.host = host
    }

    func show(_ visible: Bool) {
        guard visible else { releaseHand(); return }
        guard NSCursor.responds(to: #selector(NSCursor.javaSetAllowsCursorSet(inBackground:))),
              NSEvent.pressedMouseButtons == 0, let current = NSCursor.currentSystem,
              !isHand(current), let chat = frontmostChat else { return }
        if port == nil { installFilter(for: chat.pid) }
        guard let port, CGEvent.tapIsEnabled(tap: port) else { return }
        previous = current
        set(.pointingHand)
        watchForResets(settlingFor: .milliseconds(350))
    }

    /// Window changes can restore the host's I-beam long after the pointer
    /// stops moving. While a seek target owns the hand, check only the cursor
    /// shape. Keep the more expensive word lookup on its own schedule.
    private func watchForResets(settlingFor duration: Duration) {
        settlingUntil = max(settlingUntil, .now + duration)
        guard cursorWatch == nil else { return }
        cursorWatch = Task { [weak self] in
            while let until = self?.settlingUntil, !Task.isCancelled {
                let interval: Duration = ContinuousClock.now < until ? .milliseconds(2) : .milliseconds(8)
                try? await Task.sleep(for: interval, tolerance: .zero)
                guard !Task.isCancelled, let self else { return }
                if let current = NSCursor.currentSystem, !self.isHand(current) {
                    self.show(true)
                }
            }
        }
    }

    private func stopWatching() {
        cursorWatch?.cancel()
        cursorWatch = nil
        settlingUntil = .now
    }

    private func handle(_ point: CGPoint) -> Bool {
        guard frontmostChat != nil, handlesMove(point) else {
            // Let the chat handle this exit, including any native link hover.
            stopWatching()
            return false
        }
        watchForResets(settlingFor: .milliseconds(17))
        return true
    }

    private var frontmostChat: ChatTarget? {
        guard let target = host(), target == ChatTarget.frontmost else { return nil }
        return target
    }

    private func isHand(_ cursor: NSCursor) -> Bool {
        let hand = NSCursor.pointingHand
        return cursor.hotSpot == hand.hotSpot && cursor.image.size == hand.image.size
    }

    private func releaseHand() {
        stopWatching()
        if let port { CFMachPortInvalidate(port) }
        port = nil
        defer { previous = nil }
        // The chat may have already set a new cursor for a link or editor.
        guard let previous, frontmostChat != nil, let current = NSCursor.currentSystem,
              isHand(current), current.image.tiffRepresentation == NSCursor.pointingHand.image.tiffRepresentation else { return }
        set(previous)
    }

    private func set(_ cursor: NSCursor) {
        NSCursor.javaSetAllowsCursorSet(inBackground: true)
        defer { NSCursor.javaSetAllowsCursorSet(inBackground: false) }
        cursor.set()
    }

    /// The per-process tap runs after macOS has positioned the pointer.
    /// No button, drag, scroll or keyboard events enter this callback.
    private func installFilter(for pid: pid_t) {
        port = CGEvent.tapCreateForPid(
            pid: pid, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.mouseMoved.rawValue,
            callback: { _, type, event, context in
                guard type == .mouseMoved, let context else { return Unmanaged.passUnretained(event) }
                let hand = Unmanaged<PointingHand>.fromOpaque(context).takeUnretainedValue()
                let point = event.location
                let handled = MainActor.assumeIsolated { hand.handle(point) }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        if let port {
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    isolated deinit { releaseHand() }
}
