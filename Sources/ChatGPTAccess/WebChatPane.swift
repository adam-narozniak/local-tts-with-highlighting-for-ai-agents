import Foundation

/// Discovery only collects structure and known labels. A second pass
/// requests text solely from the bodies identified by the host parser.
enum WebChatElement {
    case ignore, container, composer, editor, body
    case speaker(String)
    case controlIcon(String)
}

protocol WebChatParser {
    static var activeActions: Set<String> { get }
    static func usesIdentifier(_ node: Node) -> Bool
    static func tracksButton(_ node: Node) -> Bool
    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement
    static func panes(in window: Node) -> [WebChatPane]
    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane) -> Transcript
}

extension WebChatParser {
    static func usesIdentifier(_ node: Node) -> Bool { false }
    static func tracksButton(_ node: Node) -> Bool { false }
}

/// A visible session can be the editor's chat, a tab, or one of several
/// workspace panes. The composer can be outside the scroll view entirely.
struct WebChatPane {
    let viewport: String
    var container: String
    var column: String?
    var header: String?
    var jumpOverlay: String?
    var timelineRail: String?
    var speakerLabels = [String: String]()
    var gutterControls = [String]()
    var topInset: CGFloat = 0
    var footer: String?
    var editors = [String]()
    var streaming = false
    var stickyPrompts = Set<String>()
    /// Reply ID to the row that can cover it, even when that row is an editor.
    var pinnedAbove = [String: String]()
    var completedReplies = Set<String>()
    var turns = [Transcript.Blocks]()
    var clips = [String: String]()
    /// A preview can cover only part of its own multi-paragraph prompt.
    var pinnedAboveBody = [String: String]()

    /// The pinned header spans the entire content width. A partially covered
    /// line can still contribute its visible lower portion.
    static func clip(_ rect: CGRect, below header: CGRect) -> CGRect? {
        guard rect.intersects(header) else { return rect }
        let visible = rect.minY < header.minY
            ? rect.divided(atDistance: header.minY - rect.minY, from: .minYEdge).slice
            : rect.divided(atDistance: header.maxY - rect.minY, from: .minYEdge).remainder
        return WordGeometry.visiblePart(of: rect, in: visible)
    }

    // Keep consecutive inline runs together when Chromium omits the paragraph.
    // A bare AXCodeStyleGroup at the top level would otherwise start a fence.
    static func paragraphs(_ body: Node) -> [Node] {
        if body.role == "AXTable" { return [body] }
        var blocks = [Node]()
        var inline = [Node]()
        func flush() {
            guard let first = inline.first else { return }
            blocks.append(Node(id: first.id, role: "AXGroup", children: inline))
            inline.removeAll()
        }
        for child in body.children {
            if child.role == "AXStaticText" || child.isLink
                || child.subrole.hasSuffix("StyleGroup") && !child.isCodeBlock {
                inline.append(child)
            } else {
                flush()
                blocks.append(child)
            }
        }
        flush()
        return blocks
    }
}
