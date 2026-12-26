import AppKit
import SwiftUI

/// The only window that takes focus is Settings, opened explicitly from the menu.
@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusMenu: StatusMenu!
    private var preferences: NSWindow?
    private var item: NSStatusItem!
    private var model: AppModel!

    static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel(updates: AppUpdates.live())
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Local TTS")
        updateToolTip()
        statusMenu = StatusMenu(model: model)
        item.menu = statusMenu.menu
        model.updates.onStateChange = { [weak self] in self?.updateToolTip() }
        model.showMenu = { [weak self] in self?.showMenu() }
        model.showSettings = { [weak self] in self?.showSettings() }
        model.start()
    }

    private func updateToolTip() {
        if let version = model.updates.availableVersion {
            item.button?.toolTip = "Local TTS — Update \(version) available"
        } else {
            item.button?.toolTip = "Local TTS for ChatGPT, Antigravity and Hermes Agent"
        }
    }

    private func showSettings() {
        if preferences == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            window.title = "Local TTS Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            preferences = window
        }
        model.settingsVisible = true
        NSApp.activate()
        preferences?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.settingsVisible = false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    private func showMenu() {
        if let button = item.button { statusMenu.show(from: button) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return true
    }
}
