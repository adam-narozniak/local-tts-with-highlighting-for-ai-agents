import Foundation

/// A side tab owns a separate transcript even when the main chat and the
/// side chat show the same text. Its identity expires with its scroll view.
public enum ChatPane: Hashable, Sendable {
    case main
    case side(String)

    // Long Xcode replies and ChatGPT side tabs can open at the end. In Antigravity,
    // switching ends can move Play an entire pane in one scroll step.
    func canAnchorLastLine(in app: ChatApp) -> Bool {
        (app == .chatGPT || app == .xcode) && self != .main
    }
}

public struct ChatWindowSnapshot: Sendable {
    public let panes: [ChatPane: ChatSnapshot]
    public let focused: ChatPane?

    /// Selection can be reported by the entire Chromium web area. Don't
    /// guess between repeated text when neither geometry nor focus resolves it.
    public var selectedPane: ChatPane? {
        let matches = panes.filter { $0.value.selection != nil }
        if matches.count == 1 { return matches.keys.first }
        if let focused, matches[focused] != nil { return focused }
        return nil
    }

    public var commandPane: ChatPane? {
        if let focused, panes[focused] != nil { return focused }
        if panes[.main] != nil { return .main }
        return panes.count == 1 ? panes.keys.first : nil
    }
}

/// Traverse shell metadata only. Never relax the transcript's own exclusion
/// rules for complementary regions, tabs, or navigation inside a message.
enum ChatGPTPath {
    case shell, main, complementary, tab

    func entering(_ node: Node) -> Self? {
        guard !node.isControl, !node.isLink,
              node.role != "AXWebArea" || self == .shell,
              node.classes.isDisjoint(with: ["app-shell-left-panel", "hidden", "invisible"]) else { return nil }
        switch node.subrole {
        case "AXLandmarkMain": return self == .shell ? .main : nil
        case "AXLandmarkComplementary": return self == .main ? .complementary : nil
        case "AXTabPanel": return self == .complementary ? .tab : nil
        default: return node.excluded ? nil : self
        }
    }

    func pane(for node: Node, conversation: @autoclosure () -> Bool) -> ChatPane? {
        switch self {
        case .shell, .main:
            if node.classes.contains("thread-scroll-container") || node.subrole == "AXLandmarkRegion" && conversation() {
                return .main
            }
        case .tab:
            if node.classes.contains("thread-scroll-container") { return .side(node.id) }
        case .complementary: break
        }
        return nil
    }
}
