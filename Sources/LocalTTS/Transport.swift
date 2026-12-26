import ChatGPTAccess
import SwiftUI

/// The web player is centered on the readable column. The desktop viewport
/// excludes sidebars and starts just below the 46-point conversation header.
enum TransportLayout {
    static let width: CGFloat = 560
    static let height: CGFloat = 60

    static func frame(in viewport: CGRect, app: ChatApp? = nil) -> CGRect? {
        // The default VS Code secondary sidebar can be only 289 pt.
        let margin: CGFloat = app == .vsCode && viewport.width < 300 ? 6 : 12
        guard viewport.width - 2 * margin >= 276 else { return nil }
        let width = min(Self.width, viewport.width - 2 * margin)
        // AppKit floors a half-point window origin. Match it so an odd
        // chat width doesn't request another move on every layout pass.
        let x = (viewport.midX - width / 2).rounded(.down)
        // Leave the entire pinned prompt visible in editor chat panes.
        let clearance: CGFloat = app == .cursor || app == .vsCode || app == .kiro || app == .xcode ? height : 42
        return CGRect(x: x, y: viewport.minY - clearance, width: width, height: height)
    }
}

/// Keep explicit, light colors in both appearances, matching the web player.
struct Transport: View {
    let model: AppModel
    private var player: Player { model.player }
    private let ink = Color(rgb: 0x0f172a)
    private let detail = Color(rgb: 0x64748b)

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 460
            let small = geometry.size.width < 360
            HStack(spacing: compact ? 3 : 12) {
                Button(action: model.toggle) {
                    ZStack {
                        if player.state == .preparing || player.state == .waiting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(rgb: 0x334155))
                        }
                    }
                    .frame(width: small ? 28 : 42, height: 42)
                }
                .accessibilityLabel(player.playing ? "Pause reading" : "Resume reading")
                .help(player.playing ? "Pause reading" : "Resume reading")

                let progress = player.progress
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.timeText)
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(ink)
                        .help("Elapsed time / estimated total at this speed")
                    Text(progress.wordText)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(detail)
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: small ? 0 : 3) {
                    speedButton("minus", title: "Decrease speed", direction: -1)
                    Text(model.speedLabel)
                        .font(.system(size: 13, weight: .bold)).monospacedDigit()
                        .foregroundStyle(ink).frame(width: 46)
                    speedButton("plus", title: "Increase speed", direction: 1)
                }
                Button(action: model.toggleFollow) {
                    Group {
                        if compact {
                            Image(systemName: model.following ? "scope" : "circle.dashed")
                        } else {
                            Text(model.following ? "Follow" : "Follow off")
                        }
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(model.following ? ink : Color(rgb: 0x475569))
                    .frame(width: compact ? 32 : 84, height: 32)
                    .background(ink.opacity(model.following ? 0.06 : 0), in: Capsule())
                }
                .help("Follow the spoken word")
                .accessibilityLabel(model.following ? "Turn off follow" : "Turn on follow")
                Button(action: model.stop) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(detail)
                        .frame(width: compact ? 28 : 42, height: 42)
                }
                .help("Stop and close player").accessibilityLabel("Stop and close player")
            }
            .padding(.horizontal, compact ? 8 : 16)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .buttonStyle(PlayerButtonStyle())
            .background(Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(ink.opacity(0.12)))
        }
        .environment(\.colorScheme, .light)
    }

    private func speedButton(_ icon: String, title: String, direction: Int) -> some View {
        Button { model.stepSpeed(direction) } label: {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color(rgb: 0x475569))
                .frame(width: 28, height: 32)
        }
        .disabled(direction < 0 ? player.rate <= Player.speedRange.lowerBound : player.rate >= Player.speedRange.upperBound)
        .accessibilityLabel(title).help(title)
    }
}

private struct PlayerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(Color.black.opacity(configuration.isPressed ? 0.08 : 0), in: Capsule())
            .opacity(enabled ? 1 : 0.42)
    }
}
