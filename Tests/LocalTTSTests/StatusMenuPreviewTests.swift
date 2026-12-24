import AppKit
import ReaderCore
import ScreenCaptureKit
import Testing
@testable import LocalTTS

// Native menus need a real tracking session. Keep this in a separate,
// opt-in process so the ordinary previews never put a menu on screen.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TTS_MENU_PREVIEW_DIR"] != nil))
@MainActor func captureStatusMenu() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["LOCAL_TTS_MENU_PREVIEW_DIR"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let name = "LocalTTS.tests.menu.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = AppModel(defaults: defaults, volume: 0)
    model.trusted = true
    let status = StatusMenu(model: model)
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    defer { NSStatusBar.system.removeStatusItem(item) }
    let button = try #require(item.button)
    button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Local TTS")
    item.menu = status.menu
    try await Task.sleep(for: .milliseconds(200))

    for file in ["Menu.png", "MenuPlayback.png"] {
        if file == "MenuPlayback.png" {
            model.player.load(Reading([], policy: .read), streaming: true)
            model.player.toggle()
        }
        // A main-queue stall must fail the test and leave the menu closed.
        // An event-tracking timer still fires if the task below cannot run.
        let timeout = Timer(timeInterval: 3, repeats: false) { _ in
            MainActor.assumeIsolated { status.menu.cancelTracking() }
        }
        RunLoop.main.add(timeout, forMode: .common)
        defer { timeout.invalidate(); status.menu.cancelTracking() }
        status.show(from: button)
        try await Task.sleep(for: .milliseconds(350))
        try #require(status.isTracking, "The playback task must be able to run while the menu is open")
        let popup = try #require(app.windows.first { $0.isVisible && $0.level == .popUpMenu })
        let id = CGWindowID(popup.windowNumber)
        let content = try await SCShareableContent.currentProcess
        let window = try #require(content.windows.first { $0.windowID == id })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * CGFloat(filter.pointPixelScale))
        configuration.height = Int(window.frame.height * CGFloat(filter.pointPixelScale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: directory.appending(path: file))
        status.menu.cancelTracking()
        let deadline = ContinuousClock.now + .seconds(1)
        while status.isTracking && .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!status.isTracking)
    }
}
