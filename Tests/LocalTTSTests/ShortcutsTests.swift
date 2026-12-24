import AppKit
import Carbon.HIToolbox
import Testing
@testable import LocalTTS

@MainActor private func key(
    _ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags = [.control, .option]
) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                  windowNumber: 0, context: nil, characters: characters,
                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
}

@MainActor private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
    let name = "LocalTTS.shortcut.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try test(defaults)
}

@Test @MainActor func shortcutsRequireOptInEvenAfterUpgrade() throws {
    try withDefaults { defaults in
        for legacyValue in [nil, true, false] {
            defaults.set(legacyValue, forKey: "shortcuts")
            let shortcuts = Shortcuts(defaults: defaults)
            shortcuts.setActive(true)
            #expect(!shortcuts.enabled)
            for action in Shortcuts.Action.allCases {
                #expect(shortcuts.assignment(for: action) == nil)
                #expect(shortcuts.label(for: action).isEmpty)
            }
        }
    }
}

@Test @MainActor func recordChangeAndClearShortcuts() throws {
    try withDefaults { defaults in
        let first = Shortcuts(defaults: defaults)
        let left = try key(kVK_LeftArrow, "\u{F702}")
        let right = try key(kVK_RightArrow, "\u{F703}")
        #expect(first.assign(left, to: .slower) == nil)
        #expect(!first.enabled)
        #expect(first.assignment(for: .slower) == "⌃⌥←")
        #expect(first.label(for: .slower).isEmpty)
        first.enabled = true

        let next = Shortcuts(defaults: defaults)
        #expect(next.enabled)
        #expect(next.label(for: .slower) == "⌃⌥←")
        #expect(next.assign(right, to: .slower) == nil)
        #expect(next.label(for: .slower) == "⌃⌥→")
        #expect(next.assign(left, to: .faster) == nil)
        next.clear(.slower)
        next.enabled = false

        let restored = Shortcuts(defaults: defaults)
        #expect(!restored.enabled)
        #expect(restored.assignment(for: .slower) == nil)
        #expect(restored.assignment(for: .faster) == "⌃⌥←")
        #expect(restored.label(for: .faster).isEmpty)
    }
}

@Test @MainActor func rejectTypingAndDuplicateShortcutsWithoutOverwriting() throws {
    try withDefaults { defaults in
        let shortcuts = Shortcuts(defaults: defaults)
        let chord = try key(kVK_Space, " ", [.command, .shift])
        #expect(shortcuts.assign(chord, to: .toggle) == nil)
        #expect(shortcuts.assign(chord, to: .stop) != nil)
        #expect(shortcuts.assignment(for: .stop) == nil)
        for flags: NSEvent.ModifierFlags in [[], .shift, .capsLock] {
            let plain = try key(kVK_ANSI_S, "s", flags)
            #expect(shortcuts.assign(plain, to: .toggle) != nil)
        }
        let escape = try key(kVK_Escape, "\u{1B}")
        #expect(shortcuts.assign(escape, to: .toggle) != nil)
        #expect(shortcuts.assignment(for: .toggle) == "⇧⌘Space")
    }
}
