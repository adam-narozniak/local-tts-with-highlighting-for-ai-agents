import AppKit
import SwiftUI
import Testing
@testable import LocalTTS

@Test @MainActor func accessibilityGuideConnectPlacementAndBundleDetection() throws {
    _ = NSApplication.shared
    let name = "LocalTTS.tests.guide.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    let model = AppModel(defaults: defaults, volume: 0)
    defer { model.stop() }
    var guideOpens = 0
    var settingsOpens = 0
    model.showAccessibilityGuide = { guideOpens += 1 }

    // Untrusted: open both the floating setup guide and System Settings.
    model.trusted = false
    model.connect(isTrusted: false, openSettings: { settingsOpens += 1 })
    #expect(guideOpens == 1)
    #expect(settingsOpens == 1)
    #expect(!model.trusted)

    // Already trusted: flip trusted on without opening windows.
    model.connect(isTrusted: true, openSettings: { settingsOpens += 1 })
    #expect(guideOpens == 1)
    #expect(settingsOpens == 1)
    #expect(model.trusted)

    // Docks flush on the right edge of System Settings when space allows (multi-monitor safe).
    let primary = NSRect(x: 0, y: 82, width: 1512, height: 867)
    let external = NSRect(x: -67, y: 982, width: 1920, height: 1080)
    let settingsLeft = NSRect(x: -62, y: 1165, width: 723, height: 867)
    let rightDock = AccessibilityGuide.placement(settingsFrame: settingsLeft, screens: [primary, external])
    #expect(rightDock.side == .rightOfSettings)
    #expect(rightDock.origin.x == settingsLeft.maxX + 14)
    #expect(rightDock.origin.y >= external.minY + 16)
    #expect(rightDock.origin.y + AccessibilityGuide.windowSize.height <= external.maxY - 16)

    // Flips to the left edge of System Settings when System Settings sits on the right side.
    let settingsRight = NSRect(x: 1100, y: 1165, width: 723, height: 867)
    let leftDock = AccessibilityGuide.placement(settingsFrame: settingsRight, screens: [primary, external])
    #expect(leftDock.side == .leftOfSettings)
    #expect(leftDock.origin.x == settingsRight.minX - 14 - AccessibilityGuide.windowSize.width)

    // Falls back to centered standalone mode when System Settings is not open.
    let standalone = AccessibilityGuide.placement(settingsFrame: nil, screens: [primary])
    #expect(standalone.side == .standalone)

    // Non-.app test runner bundle returns nil.
    #expect(AccessibilityGuide.bundleAppURL(.main) == nil)

    // Drag source must never move the window and must accept first-click drags.
    let dragView = BundleDragView(url: URL(fileURLWithPath: "/Applications/Local TTS.app"),
                                  icon: NSImage(), onHoverChange: { _ in }, onDragChange: { _ in })
    dragView.frame = NSRect(x: 0, y: 0, width: 96, height: 96)
    #expect(!dragView.mouseDownCanMoveWindow)
    #expect(dragView.acceptsFirstMouse(for: nil))
    #expect(dragView.hitTest(NSPoint(x: 48, y: 48)) === dragView)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"] != nil))
@MainActor func previewAccessibilityGuide() throws {
    _ = NSApplication.shared
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_PREVIEW_DIR"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let name = "LocalTTS.preview.guide.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    let sampleAppURL = URL(fileURLWithPath: "/Applications/Local TTS.app")
    let model = AppModel(defaults: defaults, volume: 0)
    defer { model.stop() }
    let state = AccessibilityGuideState()
    state.dockSide = .rightOfSettings
    model.trusted = false

    func render(_ view: some View, to filename: String) throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let panel = NSPanel(contentRect: .init(origin: .zero, size: AccessibilityGuide.windowSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .aqua)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { panel.orderOut(nil) }

        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.frame.size)
        image.addRepresentation(rep)
        let data = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appending(path: filename))
    }

    try render(
        AccessibilityGuideView(model: model, state: state, appURL: sampleAppURL, previewPhase: 0.40, onOpenSettings: {}),
        to: "AccessibilityGuide.png"
    )

    model.trusted = true
    try render(
        AccessibilityGuideView(model: model, state: state, appURL: sampleAppURL, previewPhase: 0.72, onOpenSettings: {}),
        to: "AccessibilityGuideReady.png"
    )
}
