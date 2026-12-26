import AppKit
import ApplicationServices

/// Chromium builds inline text boxes asynchronously. Keep them available
/// across focus changes and restore only the settings this instance changed.
@MainActor
public final class TextLayoutAccess {
    private nonisolated static var attribute: CFString { "AXEnhancedUserInterface" as CFString }
    private struct Session {
        let process: NSRunningApplication
        let requested: AXUIElement?
    }
    private var sessions: [pid_t: Session] = [:]

    public init() {}

    public func prepare(for target: ChatTarget? = nil) {
        guard ChatReader.isTrusted else { return }
        sessions = sessions.filter { !$0.value.process.isTerminated }
        for host in ChatApp.allCases where host != .legacyChatGPT && host != .xcode && (target == nil || host == target?.app) {
            for chat in NSRunningApplication.runningApplications(withBundleIdentifier: host.rawValue)
            where sessions[chat.processIdentifier] == nil && (target == nil || chat.processIdentifier == target?.pid) {
                let app = AXUIElementCreateApplication(chat.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.3)
                guard let enabled = Self.enabled(on: app) else { continue }
                if !enabled {
                    // Electron can apply the change and still return notImplemented.
                    AXUIElementSetAttributeValue(app, Self.attribute, kCFBooleanTrue)
                    guard Self.enabled(on: app) == true else { continue }
                }
                sessions[chat.processIdentifier] = Session(process: chat, requested: enabled ? nil : app)
            }
        }
    }

    public func stop() {
        for session in sessions.values where !session.process.isTerminated {
            if let app = session.requested, Self.enabled(on: app) == true {
                AXUIElementSetAttributeValue(app, Self.attribute, kCFBooleanFalse)
            }
        }
        sessions.removeAll()
    }

    nonisolated static func enabled(on app: AXUIElement) -> Bool? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(app, attribute, &result)
        return result as? Bool
    }
}
