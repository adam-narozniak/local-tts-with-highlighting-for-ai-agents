import ChatGPTAccess
import Foundation

@MainActor
final class SeekCursor {
    struct Target {
        let word: CGRect
        let line: CGRect

        init(word: CGRect, line: CGRect? = nil) {
            self.word = word
            self.line = line ?? word
        }

        // Some native text runs report the hit character but no bounds.
        // Confirm every new point, allowing a few pixels of motion during AX.
        init(unmeasuredAt point: CGPoint) {
            word = CGRect(origin: point, size: .zero).insetBy(dx: -0.5, dy: -0.5)
            line = word.insetBy(dx: -12, dy: -2)
        }
    }

    private let host: @MainActor () -> ChatTarget?
    private let resolve: @MainActor (CGPoint) async -> Target?
    private let display: @MainActor (Bool) -> Void
    private var lookup: Task<Void, Never>?
    private var pointer: CGPoint?
    private var target: Target?
    private var refresh = ContinuousClock.now
    var viewport: CGRect? {
        didSet { if viewport != oldValue { hide() } }
    }

    init(host: @escaping @MainActor () -> ChatTarget? = { ChatTarget.frontmost },
         display: (@MainActor (Bool) -> Void)? = nil,
         resolve: @escaping @MainActor (CGPoint) async -> Target?) {
        self.host = host
        self.resolve = resolve
        if let display {
            self.display = display
        } else {
            let hand = PointingHand(host: host)
            self.display = hand.show
            hand.handlesMove = { [weak self] in self?.handleMove(at: $0) ?? false }
        }
    }

    func hide() {
        lookup?.cancel()
        lookup = nil
        pointer = nil
        if target != nil { display(false) }
        target = nil
    }

    private func inChat(_ point: CGPoint) -> Bool {
        guard let viewport, viewport.contains(point) else { return false }
        return TransportLayout.frame(in: viewport, app: host()?.app)?.contains(point) != true
    }

    /// Only take over motion inside the measured portion of the current
    /// text run. Keep the synchronous event callback free of AX requests.
    func handleMove(at point: CGPoint) -> Bool {
        guard let target else { return false }
        guard target.line.contains(point), inChat(point) else {
            // A global mouse monitor can lag behind this event. Release
            // outside the callback before the next layout tick.
            let prior = pointer
            Task { [weak self] in
                guard let self, self.pointer == prior else { return }
                self.hide()
            }
            return false
        }
        track(point)
        return true
    }

    func update(at point: CGPoint) {
        guard inChat(point) else { hide(); return }
        if let target, !target.line.contains(point) { hide() }
        track(point)
        if target != nil { display(true) }
    }

    /// A word is an exact hit. A line only keeps the existing cursor steady
    /// during travel across spaces. Clicks always use a fresh word lookup.
    private func track(_ point: CGPoint) {
        let moved = pointer != point
        pointer = point
        if .now < refresh && (!moved || target?.word.contains(point) == true) { return }
        guard lookup == nil else { return }
        lookup = Task {
            while !Task.isCancelled, let sample = pointer {
                let started = ContinuousClock.now
                let hit = await resolve(sample)
                // Bound AX request frequency and let Chromium finish the
                // initial I-beam update before setting the hand.
                try? await Task.sleep(until: started + .milliseconds(25), clock: .continuous)
                guard !Task.isCancelled, let latest = pointer else { return }
                if let hit, hit.word.contains(latest) {
                    target = hit
                    display(true)
                    break
                }
                if latest != sample {
                    if let hit, target != nil, hit.line.contains(latest) { target = hit }
                    continue
                }
                if target != nil {
                    // A brief miss is normal between words. Release if the
                    // pointer actually rests in the gap.
                    try? await Task.sleep(for: .milliseconds(65))
                    guard !Task.isCancelled else { return }
                    if pointer != sample { continue }
                    display(false)
                    target = nil
                }
                break
            }
            refresh = .now + .milliseconds(350)
            lookup = nil
        }
    }
}
