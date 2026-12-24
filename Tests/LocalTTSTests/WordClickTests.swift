import AppKit
import Testing
@testable import LocalTTS

private let word = CGPoint(x: 1032, y: -681)

private func mouse(_ type: CGEventType, at point: CGPoint = word,
                   clicks: Int64 = 1, flags: CGEventFlags = []) throws -> NSEvent {
    let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left))
    cg.setIntegerValueField(.mouseEventClickState, value: clicks)
    cg.flags = flags
    return try #require(NSEvent(cgEvent: cg))
}

@Test @MainActor func seekOnReleaseAtThePressedWord() throws {
    var click = WordClick()
    let down = try mouse(.leftMouseDown)
    let up = try mouse(.leftMouseUp, at: CGPoint(x: word.x + 1, y: word.y - 1))
    #expect(click.receive(up, gesture: .click) == nil)
    #expect(click.receive(down, gesture: .click) == nil)
    #expect(click.receive(up, gesture: .click) == word)
    #expect(click.receive(up, gesture: .click) == nil)
}

@Test @MainActor func selectingTextDoesNotSeek() throws {
    var click = WordClick()
    let down = try mouse(.leftMouseDown)
    let away = CGPoint(x: word.x + 40, y: word.y)
    let drag = try mouse(.leftMouseDragged, at: away)
    let back = try mouse(.leftMouseUp)
    #expect(click.receive(down, gesture: .click) == nil)
    #expect(click.receive(drag, gesture: .click) == nil)
    #expect(click.receive(back, gesture: .click) == nil)
    _ = click.receive(down, gesture: .click)
    let moved = try mouse(.leftMouseUp, at: away)
    #expect(click.receive(moved, gesture: .click) == nil)
    let repeated = try mouse(.leftMouseDown, clicks: 2)
    _ = click.receive(repeated, gesture: .click)
    #expect(click.receive(back, gesture: .click) == nil)
}

@Test @MainActor func onlyTheConfiguredClickSeeks() throws {
    var click = WordClick()
    let up = try mouse(.leftMouseUp)
    let down = try mouse(.leftMouseDown)
    for gesture in SeekGesture.allCases {
        _ = click.receive(down, gesture: gesture)
        #expect(click.receive(up, gesture: gesture) == (gesture == .click ? word : nil))
        let option = try mouse(.leftMouseDown, flags: .maskAlternate)
        _ = click.receive(option, gesture: gesture)
        #expect(click.receive(up, gesture: gesture) == (gesture == .option ? word : nil))
    }
    #expect(!SeekGesture.click.matches(.control))
    #expect(!SeekGesture.click.matches([.shift, .command]))
}
