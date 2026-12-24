import ChatGPTAccess
import Foundation

/// The two columns can move independently. In particular, a sample arriving
/// from the inactive column must never clear the active column's controls.
@MainActor
final class ChatPresentation {
    let id: ChatPane
    var snapshot: ChatSnapshot
    let scrolling = ScrollTracking()
    let overlays = ChatOverlays()
    private var layoutTask: Task<Void, Never>?
    private var layoutRequested = false

    init(id: ChatPane, snapshot: ChatSnapshot) {
        self.id = id
        self.snapshot = snapshot
    }

    /// One in-flight sample plus one dirty bit per column. A wheel burst
    /// should never queue stale frames or cancel every pending repaint.
    func requestLayout(scrollFrame: Bool, draw: @escaping @MainActor () async -> Void) {
        guard scrollFrame || !scrolling.isTracking else { return }
        layoutRequested = true
        guard layoutTask == nil else { return }
        layoutTask = Task {
            defer { layoutTask = nil }
            while layoutRequested && !Task.isCancelled {
                layoutRequested = false
                await draw()
            }
        }
    }

    func hide() {
        scrolling.stop()
        overlays.hide()
    }

    func close() {
        layoutTask?.cancel()
        overlays.play = nil
        hide()
    }
}
