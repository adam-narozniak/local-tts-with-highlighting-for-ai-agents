import AppKit
import Testing
@testable import LocalTTS

@Test @MainActor func messageButtonFitsGutterWithoutChangingRows() throws {
    let viewport = CGRect(x: 285, y: -1004, width: 742, height: 890)
    let line = CGRect(x: 701, y: -740, width: 135, height: 17)
    let button = try #require(MessageButton.frame(for: line, in: viewport))
    #expect(button.width == 36 && button.height == 36)
    #expect(button.minX == line.minX - 40)
    #expect(abs(button.midY - line.midY) <= 0.5)
    for y: CGFloat in [-740, 0, 740] {
        var anchor = line
        anchor.origin.y = y
        let frame = try #require(MessageButton.frame(for: anchor, in: nil))
        anchor.size.height = 18
        #expect(MessageButton.frame(for: anchor, in: nil) == frame)
    }

    let narrow = CGRect(x: viewport.minX + 27, y: line.minY, width: line.width, height: line.height)
    let compact = try #require(MessageButton.frame(for: narrow, in: viewport))
    #expect(compact.width == 26 && compact.height == 26)
    #expect(MessageButton.frame(for: narrow, in: viewport, allowNarrow: true) == compact)
    #expect(viewport.contains(compact))
    #expect(compact.maxX < narrow.minX)
    #expect(MessageButton.frame(for: narrow.offsetBy(dx: -10, dy: 0), in: viewport) == nil)
    #expect(MessageButton.frame(for: line.offsetBy(dx: 0, dy: -260), in: viewport) == nil)
    #expect(MessageButton.frame(for: line.offsetBy(dx: 0, dy: 610), in: viewport) == nil)
}

@Test @MainActor func messageButtonFitsEitherSplitChatGutter() throws {
    let main = CGRect(x: 298, y: 79, width: 336, height: 707)
    let side = CGRect(x: 635, y: 79, width: 867, height: 707)
    for pane in [main, side] {
        let line = CGRect(x: pane.minX + 16, y: 243, width: 200, height: 17)
        #expect(MessageButton.frame(for: line, in: pane) == nil)
        let button = try #require(MessageButton.frame(for: line, in: pane, allowNarrow: true))
        #expect(button.size == CGSize(width: 15, height: 30))
        #expect(button.maxX == line.minX - 1)
        #expect(pane.contains(button))
        #expect(abs(button.midY - line.midY) <= 0.5)
        #expect(MessageButton.frame(for: line.offsetBy(dx: -2, dy: 0), in: pane, allowNarrow: true) == nil)
        for y in [pane.minY + 1, pane.maxY - line.height - 1] {
            let edge = line.offsetBy(dx: 0, dy: y - line.minY)
            #expect(MessageButton.frame(for: edge, in: pane, allowNarrow: true) == nil)
        }
    }
}

@MainActor private final class ButtonTarget: NSObject {
    var count = 0
    @objc func play(_ sender: NSButton) { count += 1 }
}

@Test @MainActor func messageButtonTracksItsEntirePanel() throws {
    _ = NSApplication.shared
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    let button = MessageButton(frame: .zero)
    let target = ButtonTarget()
    button.target = target
    button.action = #selector(ButtonTarget.play(_:))
    panel.contentView = button
    button.update(active: false, playing: false)
    let cell = try #require(button.cell)
    #expect(button.acceptsFirstMouse(for: nil))
    // AppKit returns the previous action mask. A moving target must not
    // require the release to land on the same panel.
    let trackPress = ProcessInfo.processInfo.environment["LOCAL_TTS_NATIVE_INPUT_TEST"] == "1"
    let previous = button.sendAction(on: .leftMouseDown)
    #expect(previous == Int(NSEvent.EventTypeMask.leftMouseDown.rawValue))
    #expect(button.accessibilityLabel() == "Read this message")
    let sizes: [(CGFloat, CGFloat)] = [(MessageButton.targetSize, MessageButton.targetSize), (26, 26), (15, 30)]
    for (width, height) in sizes {
        panel.setFrame(CGRect(x: 10, y: 30, width: width, height: height), display: false)
        #expect(button.accessibilityFrame() == panel.frame)
        let pixels = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: pixels)
        let corner = try #require(pixels.colorAt(x: 0, y: 0))
        #expect(corner.alphaComponent > 0 && corner.alphaComponent < 0.02)
        // NSView.hitTest alone passes for an image-only button whose cell
        // tracks just the glyph. Exercise the native cell at corners too.
        for x in [0.5, width / 2, width - 0.5] {
            for y in [0.5, height / 2, height - 0.5] {
                let point = CGPoint(x: x, y: y)
                let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                                            eventNumber: 1, clickCount: 1, pressure: 1))
                #expect(button.hitTest(point) === button)
                #expect(cell.hitTest(for: event, in: button.bounds, of: button).contains(.trackableArea))
                guard trackPress else { continue }
                // Drive native tracking with a release outside the moving
                // panel. No events are sent to other processes.
                let release = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: -10, y: -10),
                                                              modifierFlags: [], timestamp: 0.1, windowNumber: panel.windowNumber,
                                                              context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
                let before = target.count
                NSApp.postEvent(release, atStart: true)
                panel.contentView?.hitTest(point)?.mouseDown(with: event)
                _ = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .eventTracking, dequeue: true)
                #expect(target.count == before + 1)
            }
        }
    }
    if trackPress { #expect(target.count == sizes.count * 9) }
    button.update(active: true, playing: true)
    #expect(button.accessibilityLabel() == "Pause")
    button.update(active: true, playing: false)
    #expect(button.accessibilityLabel() == "Resume")
}
