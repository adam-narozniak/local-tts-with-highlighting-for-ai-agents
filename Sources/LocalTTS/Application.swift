import AppKit
import SwiftUI

/// Only Settings and the first-run Accessibility setup guide take focus.
@main @MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusMenu: StatusMenu!
    private var preferences: NSWindow?
    private var accessibilityGuide: NSWindow?
    private let guideState = AccessibilityGuideState()
    private var guideDockingTask: Task<Void, Never>?
    private var guideManuallyMoved = false
    private var lastDockedOrigin: NSPoint?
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
        model.showAccessibilityGuide = { [weak self] in self?.showAccessibilityGuide() }
        model.start()
        if !model.trusted {
            model.openAccessibilitySettings()
            showAccessibilityGuide()
        }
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

    private func showAccessibilityGuide() {
        if accessibilityGuide == nil {
            let root = AccessibilityGuideView(
                model: model,
                state: guideState,
                onOpenSettings: { [weak self] in self?.model.openAccessibilitySettings() },
                onDismiss: { [weak self] in self?.accessibilityGuide?.close() }
            )
            .background(NativePopoverSurface().ignoresSafeArea())

            let controller = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: controller)
            window.title = "Local TTS"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.isMovableByWindowBackground = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.level = .floating
            window.collectionBehavior = [.moveToActiveSpace]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(AccessibilityGuide.windowSize)
            accessibilityGuide = window
        }
        guideManuallyMoved = false
        updateGuidePlacement(force: true)
        accessibilityGuide?.orderFrontRegardless()
        startGuideDocking()
    }

    private func startGuideDocking() {
        guideDockingTask?.cancel()
        guideDockingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let window = self.accessibilityGuide, window.isVisible else { break }
                self.updateGuidePlacement(force: false)
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }

    private func updateGuidePlacement(force: Bool) {
        guard let window = accessibilityGuide else { return }
        let settings = AccessibilityGuide.systemSettingsFrame()
        let screens = NSScreen.screens.map(\.visibleFrame)
        let target = AccessibilityGuide.placement(for: window.frame.size, settingsFrame: settings, screens: screens)
        if guideState.dockSide != target.side {
            guideState.dockSide = target.side
        }
        guard force || !guideManuallyMoved else { return }
        if lastDockedOrigin != target.origin || window.frame.origin != target.origin {
            lastDockedOrigin = target.origin
            window.setFrameOrigin(target.origin)
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === accessibilityGuide else { return }
        if let expected = lastDockedOrigin,
           abs(window.frame.origin.x - expected.x) > 4 || abs(window.frame.origin.y - expected.y) > 4 {
            guideManuallyMoved = true
        }
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === preferences {
            model.settingsVisible = false
        } else if notification.object as? NSWindow === accessibilityGuide {
            guideDockingTask?.cancel()
            guideDockingTask = nil
        }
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
