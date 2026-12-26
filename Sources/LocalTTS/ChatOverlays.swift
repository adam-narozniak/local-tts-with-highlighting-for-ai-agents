import AppKit
import ChatGPTAccess
import SwiftUI

extension ChatApp {
    var allowsNarrowButtons: Bool { self != .legacyChatGPT }
}

/// Chromium/Accessibility measures downwards from the top of the primary display.
/// Convert only at the window boundary, including displays above the primary one.
@MainActor
final class ChatOverlays {
    private var buttons = [String: NSPanel]()
    private let controls = makePanel()
    private let marker = makePanel()
    private let ink = HighlightView()
    var play: ((String) -> Void)?

    init() {
        marker.contentView = ink
        marker.ignoresMouseEvents = true
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        // These panels track fixed points in ChatGPT. AppKit's default
        // zoom moves them off target and leaves old panels fading on top.
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        return panel
    }

    private static func appKit(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY,
               width: frame.width, height: frame.height)
    }

    static func screen(for viewport: CGRect) -> NSScreen? {
        let area = appKit(viewport)
        func overlap(_ screen: NSScreen) -> CGFloat {
            let common = area.intersection(screen.frame)
            return common.width * common.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }
    }

    func hide() {
        if !buttons.isEmpty { showButtons([:]) }
        if controls.isVisible { controls.orderOut(nil) }
        hideHighlight()
    }

    func showControls(in viewport: CGRect?, model: AppModel, app: ChatApp? = nil) {
        guard let viewport, let position = TransportLayout.frame(in: viewport, app: app) else {
            if controls.isVisible { controls.orderOut(nil) }
            return
        }
        let frame = Self.appKit(position)
        if !(controls.contentView is NSHostingView<Transport>) {
            let host = NSHostingView(rootView: Transport(model: model))
            host.sizingOptions = []
            controls.contentView = host
        }
        if controls.frame != frame { controls.setFrame(frame, display: true) }
        if !controls.isVisible { controls.orderFrontRegardless() }
    }

    func showButtons(_ frames: [String: CGRect], active: String? = nil, playing: Bool = false,
                     viewport: CGRect? = nil, allowNarrow: Bool = false) {
        let targets = frames.compactMapValues { MessageButton.frame(for: $0, in: viewport, allowNarrow: allowNarrow) }
        for id in buttons.keys where targets[id] == nil {
            buttons.removeValue(forKey: id)?.orderOut(nil)
        }
        for (id, frame) in targets {
            let box = Self.appKit(frame)
            let panel = buttons[id] ?? button(id)
            buttons[id] = panel
            (panel.contentView as? MessageButton)?.update(active: id == active, playing: playing)
            if panel.frame.size != box.size {
                panel.setFrame(box, display: true)
            } else if panel.frame.origin != box.origin {
                panel.setFrameOrigin(box.origin)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    private func button(_ id: String) -> NSPanel {
        let panel = Self.makePanel()
        let button = MessageButton(frame: .zero)
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.target = self
        button.action = #selector(startMessage)
        panel.contentView = button
        return panel
    }

    @objc private func startMessage(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { play?(id) }
    }

    func hideHighlight() {
        if marker.isVisible { marker.orderOut(nil) }
    }

    func highlight(_ layout: OverlayLayout, text: String = "", style: HighlightStyle = .init()) {
        // Moving even a click-through panel can reset a stationary seek cursor
        // to the host's I-beam. Move the ink inside a stable pane instead.
        let bounds = Self.appKit(layout.viewport).integral
        let local = { (rect: CGRect) in Self.appKit(rect).offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
        ink.update(words: layout.word.map(local), sentences: layout.word.isEmpty ? [] : layout.sentence.map(local),
                   text: text, style: style)
        if marker.frame.size != bounds.size { marker.setFrame(bounds, display: true) }
        else if marker.frame.origin != bounds.origin { marker.setFrameOrigin(bounds.origin) }
        if !marker.isVisible { marker.orderFrontRegardless() }
    }
}

final class HighlightView: NSView {
    var words = [CGRect]()
    var sentences = [CGRect]()
    var style = HighlightStyle()
    var text = ""

    func update(words: [CGRect], sentences: [CGRect], text: String, style: HighlightStyle) {
        let repaintSentence = self.sentences != sentences || self.style != style
        guard repaintSentence || self.words != words || self.text != text else { return }
        // Invalidate both positions, including the outer edge of the optional
        // word frame. Most updates only need to repaint two small rectangles.
        let dirty = self.words + words + (repaintSentence ? self.sentences + sentences : [])
        self.words = words
        self.sentences = sentences
        self.text = text
        self.style = style
        for box in dirty { setNeedsDisplay(box.insetBy(dx: -3, dy: -3).integral) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        NSColor(rgb: style.sentence).withAlphaComponent(HighlightStyle.sentenceOpacity).setFill()
        for rect in sentences {
            NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: -1), xRadius: 3, yRadius: 3).fill()
        }
        let color = NSColor(rgb: style.word)
        for rect in words {
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4)
            if let label = fittedLabel(in: rect) {
                color.setFill()
                path.fill()
                let size = label.size()
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: rect.minX, yBy: rect.midY - size.height / 2)
                transform.scaleX(by: rect.width / size.width, yBy: 1)
                transform.concat()
                label.draw(at: .zero)
                NSGraphicsContext.restoreGraphicsState()
            } else {
                // Replace the sentence tint inside this shape. Stacking the
                // two translucent fills would obscure the original letters.
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                color.withAlphaComponent(HighlightStyle.wordOpacity).setFill()
                path.bounds.fill(using: .copy)
                NSGraphicsContext.restoreGraphicsState()
            }
            if style.frame {
                color.withAlphaComponent(0.32).setStroke()
                path.lineWidth = 4
                path.stroke()
                NSColor(rgb: style.text).withAlphaComponent(0.75).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    /// Accessibility cannot recolor another app's glyphs. Only attempt a
    /// replacement label when the user explicitly enables custom text.
    func fittedLabel(in rect: CGRect) -> NSAttributedString? {
        guard style.customWordText, words.count == 1, (12...40).contains(rect.height), !text.isEmpty,
              text.utf16.count <= 120, !text.contains(where: \.isNewline) else { return nil }
        // Chromium rounds the same body font to either 17 or 18 points.
        let fontSize = (17...18).contains(rect.height) ? 14.1 : rect.height * 14.1 / 17
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor(rgb: style.text)
        ])
        guard (0.8...1.24).contains(rect.width / label.size().width) else { return nil }
        return label
    }
}

final class MessageButton: NSButton {
    static let targetSize: CGFloat = 36
    private static let diameter: CGFloat = 28
    private var pause = false
    private var hovering = false

    /// The anchor's x is the shared conversation margin, even for a short
    /// right-aligned user bubble. Never put a hit target over the sidebar,
    /// composer or original text. Keep the same size for every visible row.
    static func frame(for anchor: CGRect, in viewport: CGRect?, allowNarrow: Bool = false) -> CGRect? {
        let left = viewport?.minX ?? -.infinity
        let width = min(targetSize, (anchor.minX - left - 1).rounded(.down))
        // A split pane can have only 16 points before the text.
        // Keep a tall click target in the gutter as the circle shrinks.
        guard width >= (allowNarrow ? 14 : 26) else { return nil }
        let height: CGFloat = width < 26 ? 30 : width
        let x = max(left, anchor.minX - MessageAnchors.buttonOffset)
        // Round ties in the same direction above and below the main
        // display. Chromium can report the same line as 17 or 18 pt high.
        let box = CGRect(x: x, y: floor(anchor.midY - height / 2 + 0.5), width: width, height: height)
        if let viewport, !viewport.contains(box) { return nil }
        return box
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Borderless image cells shrink their trackable area to the glyph.
        // Keep native button tracking across the whole panel and draw the
        // circle ourselves. Commit on press before a moving message can shift.
        isBordered = true
        title = ""
        sendAction(on: .leftMouseDown)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityFrame() -> NSRect {
        window?.convertToScreen(convert(bounds, to: nil)) ?? super.accessibilityFrame()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    func update(active: Bool, playing: Bool) {
        let label = active ? (playing ? "Pause" : "Resume") : "Read this message"
        guard toolTip != label else { return }
        toolTip = label
        setAccessibilityLabel(label)
        pause = active && playing
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Fully transparent pixels of a clear panel can pass clicks through
        // to the underlying app. Keep the entire margin hit-testable.
        NSColor.white.withAlphaComponent(0.01).setFill()
        dirtyRect.fill(using: .copy)
        let diameter = min(Self.diameter, bounds.width, bounds.height)
        let circle = NSBezierPath(ovalIn: CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                                                 width: diameter, height: diameter).insetBy(dx: 0.5, dy: 0.5))
        let accent = hovering || isHighlighted
        NSColor(white: isHighlighted ? 0.93 : 1, alpha: 0.92).setFill()
        circle.fill()
        NSColor(rgb: accent ? 0x0f766e : 0xd1d5db).setStroke()
        circle.stroke()
        NSColor(rgb: accent ? 0x0f766e : 0x374151).setFill()
        let x = bounds.midX, y = bounds.midY
        let scale = min(1, diameter / 22)
        if pause {
            for dx: CGFloat in [-5, 2] {
                let bar = CGRect(x: x + dx * scale, y: y - 6 * scale, width: 3 * scale, height: 12 * scale)
                NSBezierPath(roundedRect: bar, xRadius: scale, yRadius: scale).fill()
            }
        } else {
            let triangle = NSBezierPath()
            triangle.move(to: NSPoint(x: x - 2 * scale, y: y - 4.5 * scale))
            triangle.line(to: NSPoint(x: x - 2 * scale, y: y + 4.5 * scale))
            triangle.line(to: NSPoint(x: x + 5.5 * scale, y: y))
            triangle.close()
            triangle.fill()
        }
    }
}
