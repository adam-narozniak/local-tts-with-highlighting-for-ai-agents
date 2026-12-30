import AppKit

/// Exact matches only. Electron helper processes and browsers are never targets.
public enum ChatApp: String, CaseIterable, Sendable {
    case chatGPT = "com.openai.codex"
    case legacyChatGPT = "com.openai.chat"
    case claude = "com.anthropic.claudefordesktop"
    case openCode = "ai.opencode.desktop"
    case devin = "com.exafunction.windsurf"
    case t3Code = "com.t3tools.t3code"
    case cursor = "com.todesktop.230313mzl4w4u92"
    case kiro = "dev.kiro.desktop"
    case xcode = "com.apple.dt.Xcode"
    case vsCode = "com.microsoft.VSCode"
    case antigravity = "com.google.antigravity"
    case hermes = "com.nousresearch.hermes-bundled"
    case hermesDesktop = "com.nousresearch.hermes"

    var isHermes: Bool { self == .hermes || self == .hermesDesktop }
}

/// Pin discovery, layout and commands to the same process, even if a scan
/// finishes after the user activates another supported application.
public struct ChatTarget: Equatable, Sendable {
    public let app: ChatApp
    public let pid: pid_t

    public init(app: ChatApp, pid: pid_t) {
        self.app = app
        self.pid = pid
    }

    public init?(_ application: NSRunningApplication?) {
        guard let application, !application.isTerminated,
              let id = application.bundleIdentifier, let app = ChatApp(rawValue: id) else { return nil }
        self.init(app: app, pid: application.processIdentifier)
    }

    @MainActor public static var frontmost: ChatTarget? {
        ChatTarget(NSWorkspace.shared.frontmostApplication)
    }

    @MainActor public static func forCommand(previous: ChatTarget?) -> ChatTarget? {
        if let frontmost { return frontmost }
        let running = ChatApp.allCases.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue)
        }.compactMap(ChatTarget.init)
        return backgroundTarget(previous: previous, running: running)
    }

    /// The menu can take focus. Never let a closed conversation silently
    /// redirect a command to another chat just because it is still running.
    static func backgroundTarget(previous: ChatTarget?, running: [ChatTarget]) -> ChatTarget? {
        if let previous { return running.contains(previous) ? previous : nil }
        return running.count == 1 ? running.first : nil
    }
}
