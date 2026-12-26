import AppKit
import CoreGraphics
import Observation
import SwiftUI

@Observable @MainActor
final class AccessibilityGuideState {
    var dockSide: AccessibilityGuide.DockSide = .standalone
}

/// Minimal native macOS companion card that docks flush beside System Settings →
/// Accessibility so the user can drag `Local TTS.app` straight across into the
/// Accessibility list without opening Finder.
struct AccessibilityGuideView: View {
    @Bindable var model: AppModel
    @Bindable var state: AccessibilityGuideState
    var appURL: URL? = AccessibilityGuide.bundleAppURL()
    var previewPhase: Double? = nil
    var onOpenSettings: () -> Void
    var onResetPermission: () async -> Bool = { await AccessibilityGuide.resetStoredPermission() }
    var onDismiss: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHoveringIcon = false
    @State private var isDraggingIcon = false
    @State private var resetting = false
    @State private var resetNote: String?

    var body: some View {
        VStack(spacing: 14) {
            dragStage
                .padding(.top, 28)

            VStack(spacing: 4) {
                Text(model.trusted ? "Accessibility Enabled" : "Drag to Accessibility")
                    .font(.system(size: 15, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            footer
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(width: AccessibilityGuide.windowSize.width,
               height: AccessibilityGuide.windowSize.height)
        .onChange(of: model.trusted) { _, granted in
            guard granted else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(900))
                if model.trusted { onDismiss() }
            }
        }
    }

    private var subtitle: String {
        if model.trusted { return "Ready to read your chats" }
        switch state.dockSide {
        case .rightOfSettings: return "Drop into the list on the left"
        case .leftOfSettings: return "Drop into the list on the right"
        case .standalone: return "Drop into System Settings → Accessibility"
        }
    }

    private var dragStage: some View {
        let icon = AccessibilityGuide.appIcon(for: appURL)
        let pauseMotion = reduceMotion || model.trusted || isDraggingIcon || state.dockSide == .standalone
        let staticPhase = previewPhase ?? (pauseMotion ? 0 : nil)

        return Group {
            if let staticPhase {
                stageContent(phase: staticPhase, animateGlide: previewPhase != nil && !model.trusted, icon: icon)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                    let cycle = 2.8
                    let raw = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: cycle) / cycle
                    stageContent(phase: raw < 0 ? raw + 1 : raw, animateGlide: true, icon: icon)
                }
            }
        }
        .frame(height: 108)
    }

    private func stageContent(phase: Double, animateGlide: Bool, icon: NSImage) -> some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let midY = proxy.size.height / 2
            let iconSize: CGFloat = 68
            let pointsLeft = state.dockSide == .rightOfSettings
            let docked = state.dockSide != .standalone && !model.trusted

            let anchorX: CGFloat = !docked ? w / 2 : (pointsLeft ? w - 44 : 44)
            let targetX: CGFloat = pointsLeft ? -6 : w + 6

            // Smooth physical pickup → glide straight off the edge toward System Settings.
            let glide = smoothstep(from: 0.16, to: 0.78, value: phase)
            let ghostIn = smoothstep(from: 0.08, to: 0.18, value: phase)
            let ghostOut = 1 - smoothstep(from: 0.62, to: 0.80, value: phase)
            let ghostOpacity = animateGlide && docked ? 0.42 * ghostIn * ghostOut : 0
            let ghostX = lerp(anchorX, targetX, glide)
            let ghostScale = 0.96 + 0.06 * sin(glide * .pi)
            let ghostLift = -3 * sin(glide * .pi)

            ZStack {
                // Cascading directional chevrons pointing toward the real System Settings window.
                if docked {
                    let chevronName = pointsLeft ? "chevron.left" : "chevron.right"
                    let chevronCenterX = pointsLeft ? 54 : w - 54
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { idx in
                            let order = pointsLeft ? (2 - idx) : idx
                            let wave = chevronPulse(phase: phase, index: order, animated: animateGlide)
                            Image(systemName: chevronName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.14 + 0.48 * wave))
                        }
                    }
                    .position(x: chevronCenterX, y: midY)
                }

                // Subtle neutral resting outline under the real draggable icon.
                if docked {
                    RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(.quaternary)
                        .frame(width: iconSize - 6, height: iconSize - 6)
                        .position(x: anchorX, y: midY)
                }

                // Real draggable Local TTS.app icon.
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: iconSize, height: iconSize)
                        .scaleEffect(isDraggingIcon ? 0.94 : (isHoveringIcon && !model.trusted ? 1.06 : 1.0))
                        .shadow(color: .black.opacity(isHoveringIcon ? 0.22 : 0.14),
                                radius: isHoveringIcon ? 10 : 6,
                                y: isHoveringIcon ? 5 : 3)
                        .animation(.spring(duration: 0.22, bounce: 0.2), value: isHoveringIcon)
                        .animation(.easeOut(duration: 0.15), value: isDraggingIcon)

                    if model.trusted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white, .green)
                            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                            .offset(x: 4, y: 4)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: iconSize + 28, height: iconSize + 28)
                .overlay {
                    if let appURL, !model.trusted {
                        AppBundleDragSource(
                            url: appURL,
                            icon: icon,
                            onHoverChange: { isHoveringIcon = $0 },
                            onDragChange: { isDraggingIcon = $0 }
                        )
                    }
                }
                .position(x: anchorX, y: midY)

                // Soft gliding ghost + pointer demonstrating dragging straight into System Settings.
                if ghostOpacity > 0.01 {
                    ZStack(alignment: .bottomTrailing) {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: iconSize, height: iconSize)
                            .scaleEffect(ghostScale)
                            .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                            .opacity(ghostOpacity)
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .shadow(color: Color(nsColor: .windowBackgroundColor), radius: 1.5)
                            .opacity(min(1, ghostOpacity * 2.1))
                            .offset(x: 2, y: 4)
                    }
                    .position(x: ghostX, y: midY + ghostLift)
                    .allowsHitTesting(false)
                }
            }
            .clipped()
        }
    }

    @ViewBuilder private var footer: some View {
        if model.trusted {
            EmptyView()
        } else if state.dockSide == .standalone {
            Button("Open Accessibility Settings") { onOpenSettings() }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        } else if let resetNote {
            Text(resetNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        } else {
            Button(resetting ? "Resetting…" : "Already enabled? Reset old entry") {
                guard !resetting else { return }
                resetting = true
                Task {
                    let ok = await onResetPermission()
                    resetting = false
                    resetNote = ok
                        ? "Cleared — drag Local TTS again"
                        : "Remove Local TTS with − first, then drag again"
                    if ok { onOpenSettings() }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .disabled(resetting)
        }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
    }

    private func smoothstep(from start: Double, to end: Double, value: Double) -> Double {
        let clamped = max(0, min(1, (value - start) / max(0.0001, end - start)))
        return clamped * clamped * (3 - 2 * clamped)
    }

    private func chevronPulse(phase: Double, index: Int, animated: Bool) -> Double {
        guard animated else { return 0.45 }
        let center = 0.20 + Double(index) * 0.14
        let dist = abs(phase - center)
        return max(0, 1 - dist / 0.18)
    }
}

/// Native AppKit translucent background matching System Settings Light & Dark mode.
struct NativePopoverSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Native AppKit drag source writing a synchronous file URL onto the drag
/// pasteboard so System Settings → Accessibility accepts the drop directly.
private struct AppBundleDragSource: NSViewRepresentable {
    let url: URL
    let icon: NSImage
    let onHoverChange: (Bool) -> Void
    let onDragChange: (Bool) -> Void

    func makeNSView(context: Context) -> BundleDragView {
        BundleDragView(url: url, icon: icon, onHoverChange: onHoverChange, onDragChange: onDragChange)
    }

    func updateNSView(_ nsView: BundleDragView, context: Context) {
        nsView.url = url
        nsView.icon = icon
        nsView.onHoverChange = onHoverChange
        nsView.onDragChange = onDragChange
    }
}

final class BundleDragView: NSView, NSDraggingSource {
    var url: URL
    var icon: NSImage
    var onHoverChange: (Bool) -> Void
    var onDragChange: (Bool) -> Void
    private var mouseDownPoint: NSPoint?
    private var tracking: NSTrackingArea?

    init(url: URL, icon: NSImage,
         onHoverChange: @escaping (Bool) -> Void,
         onDragChange: @escaping (Bool) -> Void) {
        self.url = url
        self.icon = icon
        self.onHoverChange = onHoverChange
        self.onDragChange = onDragChange
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange(false)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.push()
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        mouseDownPoint = nil
        NSCursor.pop()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - origin.x, current.y - origin.y) >= 3 else { return }
        mouseDownPoint = nil
        NSCursor.pop()
        onDragChange(true)

        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let size = NSSize(width: 64, height: 64)
        let frame = NSRect(x: current.x - size.width / 2, y: current.y - size.height / 2,
                           width: size.width, height: size.height)
        let preview = (icon.copy() as? NSImage) ?? icon
        preview.size = size
        item.setDraggingFrame(frame, contents: preview)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic, .link]
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragChange(false)
    }
}

enum AccessibilityGuide {
    enum DockSide: Equatable, Sendable {
        case rightOfSettings
        case leftOfSettings
        case standalone
    }

    struct Placement: Equatable, Sendable {
        let origin: NSPoint
        let side: DockSide
    }

    static let windowSize = NSSize(width: 268, height: 252)
    private static let dockGap: CGFloat = 14
    private static let screenMargin: CGFloat = 16

    /// Returns the enclosing `.app` bundle URL when running from a packaged app.
    static func bundleAppURL(_ bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL
        return url.pathExtension.lowercased() == "app" ? url : nil
    }

    @MainActor
    static func appIcon(for appURL: URL?) -> NSImage {
        if let appURL {
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        if let icon = NSApp?.applicationIconImage, icon.size.width > 0 {
            return icon
        }
        return NSImage(systemSymbolName: "waveform", accessibilityDescription: "Local TTS") ?? NSImage()
    }

    /// Clear only this app's own stale Accessibility entry via Apple's
    /// documented `tccutil reset` utility so a new signing identity can be
    /// registered cleanly in System Settings.
    static func resetStoredPermission(bundleIdentifier: String? = Bundle.main.bundleIdentifier) async -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleIdentifier]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    /// Look up the live on-screen AppKit frame of macOS System Settings without
    /// requiring Accessibility permission.
    @MainActor
    static func systemSettingsFrame(screens: [NSScreen] = NSScreen.screens) -> NSRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]],
              let primaryHeight = (screens.first { $0.frame.origin == .zero } ?? screens.first)?.frame.height else {
            return nil
        }
        var best: NSRect?
        for entry in info {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let owner = entry[kCGWindowOwnerName as String] as? String,
                  owner == "System Settings" || owner == "System Preferences",
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartz = CGRect(dictionaryRepresentation: dict),
                  quartz.width >= 300, quartz.height >= 200 else { continue }
            let appKit = NSRect(x: quartz.origin.x, y: primaryHeight - quartz.maxY,
                                width: quartz.width, height: quartz.height)
            if best == nil || (appKit.width * appKit.height) > (best!.width * best!.height) {
                best = appKit
            }
        }
        return best
    }

    /// Dock flush beside System Settings (preferring the right edge next to the
    /// Accessibility list, flipping to the left if there isn't room), aligned
    /// with the list area and clamped to the containing display's visible frame.
    static func placement(for size: NSSize = windowSize,
                          settingsFrame: NSRect?,
                          screens: [NSRect]) -> Placement {
        if let settings = settingsFrame {
            let screen = screens.first { $0.intersects(settings) } ?? screens.first ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let rightX = settings.maxX + dockGap
            let leftX = settings.minX - dockGap - size.width
            let desiredY = settings.maxY - 120 - size.height
            let minY = screen.minY + screenMargin
            let maxY = max(minY, screen.maxY - size.height - screenMargin)
            let y = min(max(desiredY, minY), maxY).rounded()

            if rightX + size.width <= screen.maxX - screenMargin {
                return Placement(origin: NSPoint(x: rightX.rounded(), y: y), side: .rightOfSettings)
            }
            if leftX >= screen.minX + screenMargin {
                return Placement(origin: NSPoint(x: leftX.rounded(), y: y), side: .leftOfSettings)
            }
            let clampedX = min(max(rightX, screen.minX + screenMargin),
                               max(screen.minX + screenMargin, screen.maxX - size.width - screenMargin))
            return Placement(origin: NSPoint(x: clampedX.rounded(), y: y), side: .rightOfSettings)
        }
        let fallback = screens.first ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = (fallback.midX - size.width / 2).rounded()
        let y = (fallback.midY - size.height / 2).rounded()
        return Placement(origin: NSPoint(x: x, y: y), side: .standalone)
    }
}
