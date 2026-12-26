import ChatGPTAccess
import Foundation
import ReaderCore
import Testing
@testable import LocalTTS

// Use synthetic process identities and a waiting stream. No application is
// launched or inspected and the player never needs to synthesize audio.
@Test @MainActor func chatFocusTracksTheProcessAcrossBackgroundAndDirectSwitches() throws {
    let suite = "LocalTTS.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = AppModel(defaults: defaults, volume: 0)
    let chat = ChatTarget(app: .chatGPT, pid: 101)
    let antigravity = ChatTarget(app: .antigravity, pid: 102)
    let hermes = ChatTarget(app: .hermes, pid: 104)
    func waitForReply() {
        model.player.load(Reading([], policy: .skip), streaming: true)
        model.player.toggle()
        #expect(model.player.state == .waiting)
    }

    #expect(model.updateFocus(chat))
    waitForReply()
    #expect(!model.updateFocus(chat))
    #expect(!model.updateFocus(nil))
    #expect(model.player.state == .waiting)
    #expect(model.updateFocus(chat))
    #expect(model.player.state == .waiting)

    model.notice = "Previous conversation"
    #expect(model.updateFocus(antigravity))
    #expect(model.player.state == .idle)
    #expect(model.notice == nil)
    waitForReply()
    model.player.toggle()
    #expect(model.player.state == .paused)
    #expect(!model.updateFocus(nil))
    #expect(model.player.state == .paused)
    #expect(model.updateFocus(hermes))
    #expect(model.player.state == .idle)
    waitForReply()
    #expect(!model.updateFocus(nil))
    #expect(model.player.state == .waiting)
    #expect(model.updateFocus(chat))
    #expect(model.player.state == .idle)

    waitForReply()
    #expect(model.updateFocus(ChatTarget(app: .chatGPT, pid: 103)))
    #expect(model.player.state == .idle)
}
