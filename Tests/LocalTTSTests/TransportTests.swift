import AppKit
import ReaderCore
import SwiftUI
import Testing
@testable import LocalTTS

@Test @MainActor func transportButtonsStayPutAsPlaybackChanges() throws {
    _ = NSApplication.shared
    let suite = "LocalTTS.tests.transport.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(defaults: defaults, volume: 0)
    let player = model.player
    defer { player.stop() }

    // Use the real SwiftUI layout in a panel that never opens on screen.
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    let host = NSHostingView(rootView: Transport(model: model))
    host.sizingOptions = []
    panel.contentView = host

    func buttonFrames() -> Set<CGRect> {
        host.layoutSubtreeIfNeeded()
        // SwiftUI supplies one AppKit focus ring per button. Exclude the
        // spinner inside the Play button while waiting for streamed text.
        let frames = Set(host.subviews.map(\.frame))
        return frames.filter { frame in
            !frames.contains { $0 != frame && $0.contains(frame) }
        }
    }

    let text = String(repeating: "rain ", count: 12_500)
    let reading = Reading([Passage(id: "m", text: text)], policy: .read)
    let last = try #require(reading.words.last)
    for width: CGFloat in [TransportLayout.width, 400, 276] {
        panel.setContentSize(NSSize(width: width, height: TransportLayout.height))
        player.load(Reading([], policy: .read), streaming: true)
        player.toggle()
        let buttons = buttonFrames()
        try #require(buttons.count == 5)
        #expect(buttons.allSatisfy { host.bounds.contains($0) })

        model.toggleFollow()
        player.rate = Player.speedRange.upperBound
        #expect(buttonFrames() == buttons)
        player.toggle()
        #expect(buttonFrames() == buttons)
        player.toggle()
        #expect(buttonFrames() == buttons)

        // Stay paused when expanding to five-digit counts and hour-long times.
        player.toggle()
        player.extend(reading, streaming: true)
        player.seek(to: last.location)
        player.rate = Player.speedRange.lowerBound
        #expect(buttonFrames() == buttons)
    }
}
