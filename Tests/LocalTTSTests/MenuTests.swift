import AppKit
import ReaderCore
import Testing
@testable import LocalTTS

@MainActor private func withStatusMenu(_ check: (AppModel, StatusMenu) throws -> Void) throws {
    _ = NSApplication.shared
    let name = "LocalTTS.tests.menu.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let model = AppModel(defaults: defaults, volume: 0)
    defer { model.stop() }
    model.trusted = true
    try check(model, StatusMenu(model: model))
}

@MainActor private func visibleTitles(_ status: StatusMenu) -> [String] {
    status.menuNeedsUpdate(status.menu)
    return status.menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title }
}

private let reading = ["Read latest reply", "Read selection", "Read conversation"]
private let settings = ["-", "Settings…", "Quit Local TTS"]

@Test @MainActor func statusMenuUsesNativeCommandsAndReusesRows() throws {
    try withStatusMenu { model, status in
        let menu = status.menu
        let rows = menu.items.map(ObjectIdentifier.init)
        #expect(menu.delegate === status)
        #expect(visibleTitles(status) == reading + settings)
        let idle = menu.size
        for item in menu.items where !item.isSeparatorItem {
            #expect(item.view == nil)
            #expect(item.keyEquivalent.isEmpty)
            if !item.isHidden {
                #expect(item.target === status)
                #expect(item.action != nil)
                #expect(item.isEnabled)
            }
        }

        // Exercise repeated opening after permission, notice and playback changes.
        model.trusted = false
        #expect(visibleTitles(status) == ["Open Accessibility Settings…"] + settings)
        model.notice = "Select text in one chat message, then choose Read selection."
        model.trusted = true
        let message = try #require(model.notice)
        #expect(visibleTitles(status) == [message] + reading + settings)
        #expect(menu.item(withTitle: message)?.isEnabled == false)
        model.notice = nil
        #expect(visibleTitles(status) == reading + settings)
        #expect(menu.size == idle)
        #expect(menu.items.map(ObjectIdentifier.init) == rows)
    }
}

@Test @MainActor func statusMenuDispatchesPlaybackAndSettingsCommands() throws {
    try withStatusMenu { model, status in
        let menu = status.menu
        func choose(_ title: String) throws {
            let item = try #require(menu.item(withTitle: title))
            try #require(!item.isHidden && item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
        }
        let idle = menu.size
        // Waiting for streaming text enables playback controls without speaking.
        model.player.load(Reading([], policy: .read), streaming: true)
        model.player.toggle()
        let controls = ["Previous sentence", "Next sentence", "Stop"]
        #expect(visibleTitles(status) == reading + ["-", "Pause"] + controls + settings)
        #expect(menu.size.height > idle.height)
        try choose("Pause")
        #expect(model.player.state == .paused)
        #expect(visibleTitles(status) == reading + ["-", "Resume"] + controls + settings)
        try choose("Resume")
        #expect(model.player.state == .waiting)
        try choose("Stop")
        #expect(!model.player.active)
        #expect(visibleTitles(status) == reading + settings)
        #expect(menu.size == idle)
        var opened = 0
        model.showSettings = { opened += 1 }
        try choose("Settings…")
        #expect(opened == 1)
    }
}

@Test @MainActor func statusMenuShortcutHintsFollowOptInWithoutExtraBindings() throws {
    try withStatusMenu { model, status in
        let menu = status.menu
        let shortcut = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0, context: nil,
            characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        #expect(model.shortcuts.assign(shortcut, to: .selection) == nil)
        let item = try #require(menu.item(withTitle: "Read selection"))
        for enabled in [false, true, false] {
            model.shortcuts.enabled = enabled
            status.menuNeedsUpdate(menu)
            #expect(item.badge?.stringValue == (enabled ? "⌃⌥S" : nil))
            #expect(item.keyEquivalent.isEmpty)
        }
    }
}
