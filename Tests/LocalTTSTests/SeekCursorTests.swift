import AppKit
import JavaRuntimeSupport
import Testing
@testable import LocalTTS

private let chat = CGRect(x: 285, y: -1004, width: 742, height: 890)

// Other AppKit tests can occupy the main actor for the entire setup
// interval. Count opportunities to observe the lookup on that actor.
// The timing of the simulated pointer movements stays independent.
@MainActor private func waitForCursorUpdate(_ ready: () -> Bool) async throws {
    for _ in 0..<200 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(ready())
}

@Test @MainActor func backgroundCursorSupportIsLinked() {
    #expect(NSCursor.responds(to: #selector(NSCursor.javaSetAllowsCursorSet(inBackground:))))
}

@Test @MainActor func seekCursorTracksOnlyTheLatestWordFragment() async throws {
    let first = CGPoint(x: chat.midX, y: chat.midY)
    let last = CGPoint(x: first.x + 82, y: first.y)
    let word = CGRect(x: last.x - 12, y: last.y - 8, width: 54, height: 17)
    var samples = [CGPoint]()
    var displayed = [Bool]()
    let cursor = SeekCursor(display: { displayed.append($0) }) { point in
        samples.append(point)
        return word.contains(point) ? .init(word: word) : nil
    }
    defer { cursor.hide() }
    cursor.viewport = chat
    cursor.update(at: CGPoint(x: chat.midX, y: chat.minY))
    cursor.update(at: .zero)
    await Task.yield()
    #expect(samples.isEmpty)
    cursor.update(at: first)
    for dx in 1...81 { cursor.update(at: CGPoint(x: first.x + CGFloat(dx), y: first.y)) }
    cursor.update(at: last)
    try await waitForCursorUpdate { !displayed.isEmpty }
    #expect(samples == [last])
    #expect(displayed == [true])

    try await Task.sleep(for: .milliseconds(30))
    cursor.update(at: CGPoint(x: word.maxX - 1, y: last.y))
    await Task.yield()
    #expect(samples == [last])
    #expect(displayed.last == true)
    cursor.update(at: first)
    #expect(displayed.last == false)
    cursor.viewport = nil
    cursor.update(at: last)
    await Task.yield()
    #expect(samples == [last])
}

@Test @MainActor func cancelledHoverCannotRestoreTheHand() async throws {
    var visible = false
    var lookup: CheckedContinuation<SeekCursor.Target?, Never>?
    let cursor = SeekCursor(display: { visible = $0 }) { _ in
        await withCheckedContinuation { lookup = $0 }
    }
    cursor.viewport = chat
    cursor.update(at: CGPoint(x: chat.midX, y: chat.midY))
    try await waitForCursorUpdate { lookup != nil }
    let pending = try #require(lookup)
    cursor.hide()
    pending.resume(returning: .init(word: chat))
    try await Task.sleep(for: .milliseconds(30))
    #expect(!visible)
}

@Test @MainActor func movingIntoAGapWhileLookingUpAWordNeverShowsTheHand() async throws {
    let point = CGPoint(x: chat.midX, y: chat.midY)
    let gap = CGPoint(x: point.x + 25, y: point.y)
    var shown = false
    var samples = [CGPoint]()
    var lookup: CheckedContinuation<SeekCursor.Target?, Never>?
    let cursor = SeekCursor(display: { shown = shown || $0 }) { sample in
        samples.append(sample)
        guard sample == point else { return nil }
        return await withCheckedContinuation { lookup = $0 }
    }
    defer { cursor.hide() }
    cursor.viewport = chat
    cursor.update(at: point)
    try await waitForCursorUpdate { lookup != nil }
    let pending = try #require(lookup)
    cursor.update(at: gap)
    pending.resume(returning: .init(word: CGRect(x: point.x - 20, y: point.y - 8, width: 40, height: 17)))
    try await waitForCursorUpdate { samples.count == 2 }
    #expect(samples == [point, gap])
    #expect(!shown)
}

@Test @MainActor func handStaysUpAcrossWordsAndReleasesInAGap() async throws {
    let first = CGRect(x: chat.midX, y: chat.midY, width: 40, height: 17)
    let next = first.offsetBy(dx: 44, dy: 0)
    var changes = [Bool]()
    let cursor = SeekCursor(display: { if changes.last != $0 { changes.append($0) } }) { point in
        [first, next].first { $0.contains(point) }.map { .init(word: $0, line: first.union(next)) }
    }
    defer { cursor.hide() }
    cursor.viewport = chat
    func move(_ x: CGFloat) { cursor.update(at: CGPoint(x: x, y: first.midY)) }
    move(first.midX)
    try await waitForCursorUpdate { !changes.isEmpty }
    #expect(changes == [true])

    for x in stride(from: first.midX, through: next.midX, by: 2) {
        #expect(cursor.handleMove(at: CGPoint(x: x, y: first.midY)))
        try await Task.sleep(for: .milliseconds(9))
    }
    try await Task.sleep(for: .milliseconds(60))
    #expect(changes == [true])

    move(first.maxX + 2)
    try await Task.sleep(for: .milliseconds(200))
    #expect(changes == [true, false])
    #expect(!cursor.handleMove(at: CGPoint(x: first.midX, y: first.midY)))
}

@Test @MainActor func fastMovesAreHandledOnlyWithinTheMeasuredLine() async throws {
    let line = CGRect(x: chat.midX, y: chat.midY, width: 250, height: 17)
    let first = CGRect(origin: line.origin, size: CGSize(width: 40, height: line.height))
    let last = first.offsetBy(dx: 210, dy: 0)
    var visible = false
    var samples = [CGPoint]()
    let cursor = SeekCursor(display: { visible = $0 }) { point in
        samples.append(point)
        return [first, last].first { $0.contains(point) }.map { .init(word: $0, line: line) }
    }
    defer { cursor.hide() }
    cursor.viewport = chat
    let start = CGPoint(x: first.midX, y: first.midY)
    let end = CGPoint(x: last.midX, y: last.midY)
    #expect(!cursor.handleMove(at: start))
    cursor.update(at: start)
    try await waitForCursorUpdate { visible }
    #expect(visible)
    #expect(!cursor.handleMove(at: CGPoint(x: line.maxX + 1, y: line.midY)))
    #expect(!cursor.handleMove(at: CGPoint(x: line.midX, y: line.maxY + 1)))
    #expect(cursor.handleMove(at: end))
    // The event callback must return before accessing ChatGPT.
    #expect(samples == [start])
    try await Task.sleep(for: .milliseconds(60))
    #expect(samples == [start, end])
    #expect(visible)
    cursor.viewport = nil
    #expect(!visible)
    #expect(!cursor.handleMove(at: end))
}

@Test @MainActor func movingOnNativeTextWithoutUsableBoundsKeepsTheHand() async throws {
    var changes = [Bool]()
    let cursor = SeekCursor(display: { if changes.last != $0 { changes.append($0) } }) { point in
        .init(unmeasuredAt: point)
    }
    cursor.viewport = chat
    cursor.update(at: CGPoint(x: chat.midX, y: chat.midY))
    try await waitForCursorUpdate { !changes.isEmpty }
    for x in 1...25 {
        cursor.update(at: CGPoint(x: chat.midX + CGFloat(x), y: chat.midY))
        try await Task.sleep(for: .milliseconds(7))
    }
    try await Task.sleep(for: .milliseconds(60))
    #expect(changes == [true])
    cursor.hide()
    #expect(changes == [true, false])
}
