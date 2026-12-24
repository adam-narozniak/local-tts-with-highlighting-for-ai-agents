import AppKit

/// AppKit owns positioning, tracking and dismissal. Keep the same native
/// items across openings so the click path only updates command state.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu(title: "Local TTS")
    private(set) var isTracking = false
    private let model: AppModel
    private let notice = NSMenuItem()
    private let access = NSMenuItem()
    private let toggle = NSMenuItem()
    private let updateItem = NSMenuItem()
    private var readingItems: [NSMenuItem] = []
    private var playbackItems: [NSMenuItem] = []
    private var shortcuts: [(NSMenuItem, Shortcuts.Action)] = []

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self

        notice.isEnabled = false
        notice.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        menu.addItem(notice)
        access.subtitle = "Enable Local TTS to read chats."
        access.toolTip = "If Local TTS is missing, click + and select it in your Applications folder."
        add("Open Accessibility Settings…", "accessibility", #selector(connect), item: access)
        readingItems = [
            add("Read latest reply", "play.fill", #selector(readLatest), .latest),
            add("Read selection", "text.cursor", #selector(readSelection), .selection),
            add("Read conversation", "bubble.left.and.bubble.right", #selector(readConversation))
        ]
        let divider = NSMenuItem.separator()
        menu.addItem(divider)
        playbackItems = [
            divider,
            add("Pause", "pause.fill", #selector(togglePlayback), .toggle, item: toggle),
            add("Previous sentence", "backward.end.fill", #selector(previousSentence)),
            add("Next sentence", "forward.end.fill", #selector(nextSentence)),
            add("Stop", "stop.fill", #selector(stop), .stop)
        ]
        menu.addItem(.separator())
        add("Settings…", "gearshape", #selector(settings))
        add("Check for Updates…", "arrow.down.circle", #selector(checkForUpdates), item: updateItem)
        add("Quit Local TTS", "power", #selector(quit))
        menuNeedsUpdate(menu)
    }

    @discardableResult
    private func add(_ title: String, _ symbol: String, _ action: Selector,
                     _ shortcut: Shortcuts.Action? = nil, item: NSMenuItem = NSMenuItem()) -> NSMenuItem {
        item.title = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.target = self
        item.action = action
        if let shortcut { shortcuts.append((item, shortcut)) }
        menu.addItem(item)
        return item
    }

    func show(from button: NSStatusBarButton) {
        guard !isTracking else { updateNotice(); return }
        // performClick runs a nested tracking loop until dismissal. Start
        // it from the run loop after the current command returns. Holding
        // a main-queue block open would stall the player's highlight clock.
        button.perform(#selector(NSControl.performClick(_:)), with: nil, afterDelay: 0, inModes: [.default])
    }

    private func updateNotice() {
        notice.title = model.notice ?? ""
        notice.isHidden = !model.trusted || model.notice == nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let player = model.player
        access.isHidden = model.trusted
        updateNotice()
        for item in readingItems { item.isHidden = !model.trusted }
        for item in playbackItems { item.isHidden = !model.trusted || !player.active }
        let title = player.playing ? "Pause" : "Resume"
        if toggle.title != title {
            toggle.title = title
            toggle.image = NSImage(systemSymbolName: player.playing ? "pause.fill" : "play.fill",
                                   accessibilityDescription: nil)
        }
        // Carbon already handles the user's opt-in shortcuts. Display them
        // without creating a second binding or intercepting a recording.
        for (item, action) in shortcuts {
            let label = model.shortcuts.label(for: action)
            item.badge = label.isEmpty ? nil : NSMenuItemBadge(string: label)
        }
        let updates = model.updates
        updateItem.isHidden = !updates.isConfigured
        updateItem.isEnabled = updates.canCheckForUpdates
        if let available = updates.availableVersion {
            updateItem.title = "Update Available (\(available))…"
            updateItem.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            updateItem.badge = NSMenuItemBadge(string: "New")
        } else {
            updateItem.title = "Check for Updates…"
            updateItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            updateItem.badge = nil
        }
    }

    func menuWillOpen(_ menu: NSMenu) { isTracking = true }
    func menuDidClose(_ menu: NSMenu) { isTracking = false }

    @objc private func connect() { model.connect() }
    @objc private func readLatest() { model.read(.latest) }
    @objc private func readSelection() { model.read(.selection) }
    @objc private func readConversation() { model.read(.conversation) }
    @objc private func settings() { model.showSettings?() }
    @objc private func checkForUpdates() { model.updates.checkForUpdates() }
    @objc private func quit() { NSApp.terminate(nil) }

    // A clip may have finished while the user was navigating the menu.
    @objc private func togglePlayback() { if model.player.active { model.toggle() } }
    @objc private func previousSentence() { if model.player.active { model.player.jump(-1) } }
    @objc private func nextSentence() { if model.player.active { model.player.jump(1) } }
    @objc private func stop() { model.stop() }
}
