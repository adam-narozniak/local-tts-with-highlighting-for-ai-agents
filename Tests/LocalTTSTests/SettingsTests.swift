import AppKit
import ReaderCore
import Testing
@testable import LocalTTS

@Test func centeredAboveConversation() throws {
    for viewport in [CGRect(x: 285, y: -1004, width: 742, height: 890),
                     CGRect(x: 285, y: -1004, width: 1568, height: 890),
                     CGRect(x: 285, y: -1004, width: 897, height: 890),
                     CGRect(x: -876, y: 58, width: 352, height: 790)] {
        let frame = try #require(TransportLayout.frame(in: viewport))
        #expect(frame.minX == frame.minX.rounded())
        #expect(abs(frame.midX - viewport.midX) <= 0.5)
        #expect(frame.midY < viewport.minY)
        #expect(frame.minX >= viewport.minX && frame.maxX <= viewport.maxX)
    }
}

@Test @MainActor func settingsSurviveRelaunch() throws {
    let name = "LocalTTS.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(true, forKey: "shortcuts")
    let model = AppModel(defaults: defaults, volume: 0)
    #expect(!model.shortcuts.enabled)
    #expect(model.policy == .skip)
    #expect(model.seekGesture == .click)
    #expect(model.seekGesture.matches([]))
    #expect(!model.seekGesture.matches(.option))
    #expect(model.tables == TableOptions())
    #expect(model.highlight == HighlightStyle())
    #expect(model.speedLabel == "1.00x")
    #expect(!model.player.shortPauses)
    model.player.shortPauses = true
    model.stepSpeed(-1)
    #expect(model.speedLabel == "0.95x")
    model.speedStep = 12
    model.stepSpeed(1)
    #expect(model.speedLabel == "1.07x")
    model.highlight.sentence = 0xffeaaa
    model.highlight.word = 0x441111
    model.highlight.text = 0x88ff88
    model.highlight.frame = true
    model.highlight.customWordText = true
    model.seekGesture = .shift
    model.policy = .stop
    model.tables.announceSize = true
    model.tables.announceRowNumbers = true
    model.tables.repeatColumnNames = true
    let restored = AppModel(defaults: defaults, volume: 0)
    #expect(restored.policy == .stop)
    restored.policy = .read
    #expect(AppModel(defaults: defaults, volume: 0).policy == .read)
    #expect(restored.speedStep == 12 && restored.speedLabel == "1.07x")
    #expect(restored.player.shortPauses)
    #expect(restored.highlight == model.highlight)
    #expect(restored.tables == model.tables)
    #expect(restored.seekGesture.matches(.shift))
    #expect(!restored.seekGesture.matches([.shift, .option]))
    restored.seekGesture = .off
    #expect(AppModel(defaults: defaults, volume: 0).seekGesture == .off)
}

@Test @MainActor func speedControlsReachFiveTimesAndRememberIt() throws {
    let suite = "LocalTTS.tests.speed.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(2.0, forKey: "rate")
    let model = AppModel(defaults: defaults, volume: 0)
    model.stepSpeed(1)
    #expect(model.speedLabel == "2.05x")
    model.speedStep = 12
    for _ in 0..<26 { model.stepSpeed(1) }
    #expect(model.speedLabel == "5.00x")
    let restored = AppModel(defaults: defaults, volume: 0)
    #expect(restored.player.rate == 5)
    restored.stepSpeed(-1)
    #expect(restored.speedLabel == "4.88x")
    for _ in 0..<37 { restored.stepSpeed(-1) }
    #expect(restored.player.rate == 0.6)
    defaults.set(5.01, forKey: "rate")
    #expect(AppModel(defaults: defaults, volume: 0).player.rate == 1)
}

@Test @MainActor func existingAssistantSpeakerChoiceSurvivesAddingAntigravity() throws {
    let suite = "LocalTTS.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("ChatGPT only", forKey: "speakers")
    let model = AppModel(defaults: defaults, volume: 0)
    #expect(model.speakers == .assistant)
    #expect(model.speakers.includes(.assistant))
    #expect(!model.speakers.includes(.user))
    #expect(defaults.string(forKey: "speakers") == "Assistant only")
    #expect(!model.shortcuts.enabled)
    model.speakers = .user
    #expect(AppModel(defaults: defaults, volume: 0).speakers == .user)
}

@Test @MainActor func highlightsUseSelectedInkOnlyForACompleteWord() throws {
    let view = HighlightView()
    view.text = "Hello"
    let rect = CGRect(x: 10, y: 0, width: 34, height: 17)
    view.words = [rect]
    view.style.text = 0xa840ef
    #expect(view.fittedLabel(in: rect) == nil)
    view.style.customWordText = true
    let label = try #require(view.fittedLabel(in: rect))
    let color = try #require(label.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
    #expect(color.rgb == view.style.text)
    let rounded = try #require(view.fittedLabel(in: CGRect(x: 10, y: 0, width: 34, height: 18)))
    #expect(label.size() == rounded.size())
    view.words.append(rect)
    #expect(view.fittedLabel(in: rect) == nil)
    view.words = [rect]
    #expect(view.fittedLabel(in: rect.insetBy(dx: 10, dy: 0)) == nil)
}

@Test func existingHighlightPreferencesKeepColorsAndUseOriginalLettering() throws {
    let old = Data(#"{"sentence":123,"word":456,"text":789,"frame":true}"#.utf8)
    let style = try JSONDecoder().decode(HighlightStyle.self, from: old)
    #expect(style.sentence == 123 && style.word == 456 && style.text == 789)
    #expect(style.frame)
    #expect(!style.customWordText)
}
