import AppKit
import Foundation
import Testing
@testable import LocalTTS

@Test @MainActor func automaticUpdatePreferencesSurviveRelaunchAndAllowOptOut() throws {
    let suite = "LocalTTS.tests.updates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let updates = AppUpdates(defaults: defaults)
    #expect(!updates.isConfigured)
    #expect(!updates.canCheckForUpdates)
    #expect(updates.automaticallyChecksForUpdates)
    #expect(!updates.automaticallyDownloadsUpdates)

    updates.automaticallyDownloadsUpdates = true
    #expect(updates.automaticallyDownloadsUpdates)

    // Opting out of automatic checks also disables automatic background downloads.
    updates.automaticallyChecksForUpdates = false
    #expect(!updates.automaticallyChecksForUpdates)
    #expect(!updates.automaticallyDownloadsUpdates)

    let restored = AppUpdates(defaults: defaults)
    #expect(!restored.automaticallyChecksForUpdates)
    #expect(!restored.automaticallyDownloadsUpdates)

    restored.automaticallyChecksForUpdates = true
    restored.automaticallyDownloadsUpdates = true
    let reenabled = AppUpdates(defaults: defaults)
    #expect(reenabled.automaticallyChecksForUpdates)
    #expect(reenabled.automaticallyDownloadsUpdates)
}

@Test @MainActor func sparkleConfigurationRejectsTestProcessBundle() {
    #expect(!SparkleUpdates.isValidConfiguration(in: .main))
    let version = AppVersion.from(.main)
    #expect(!version.short.isEmpty)
    #expect(!version.display.isEmpty)
}

@Test @MainActor func statusMenuShowsConfiguredUpdateActionsAndGentleRemindersInPlace() throws {
    _ = NSApplication.shared
    let suite = "LocalTTS.tests.updates.menu.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let backend = LocalUpdates(defaults: defaults, configured: true)
    var checkCount = 0
    backend.onCheck = { checkCount += 1 }
    let updates = AppUpdates(defaults: defaults, backend: backend)
    let model = AppModel(defaults: defaults, volume: 0, updates: updates)
    defer { model.stop() }
    model.trusted = true

    let status = StatusMenu(model: model)
    let menu = status.menu
    let rows = menu.items.map(ObjectIdentifier.init)

    func visibleTitles() -> [String] {
        status.menuNeedsUpdate(menu)
        return menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    #expect(visibleTitles() == [
        "Read latest reply", "Read selection", "Read conversation",
        "-", "Settings…", "Check for Updates…", "Quit Local TTS"
    ])

    let checkItem = try #require(menu.item(withTitle: "Check for Updates…"))
    #expect(checkItem.isEnabled)
    #expect(checkItem.badge == nil)
    menu.performActionForItem(at: menu.index(of: checkItem))
    #expect(checkCount == 1)

    // Gentle background update notification updates the existing row in place.
    backend.availableVersion = "0.2.0"
    #expect(visibleTitles() == [
        "Read latest reply", "Read selection", "Read conversation",
        "-", "Settings…", "Update Available (0.2.0)…", "Quit Local TTS"
    ])
    let availableItem = try #require(menu.item(withTitle: "Update Available (0.2.0)…"))
    #expect(availableItem.badge?.stringValue == "New")
    #expect(menu.items.map(ObjectIdentifier.init) == rows)

    backend.canCheckForUpdates = false
    status.menuNeedsUpdate(menu)
    #expect(!availableItem.isEnabled)

    backend.canCheckForUpdates = true
    backend.availableVersion = nil
    #expect(visibleTitles() == [
        "Read latest reply", "Read selection", "Read conversation",
        "-", "Settings…", "Check for Updates…", "Quit Local TTS"
    ])
    #expect(menu.items.map(ObjectIdentifier.init) == rows)
}
