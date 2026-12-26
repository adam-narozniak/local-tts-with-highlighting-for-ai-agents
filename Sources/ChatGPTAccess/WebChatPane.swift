import Foundation

/// Discovery only collects structure and known labels. A second pass
/// requests text solely from the bodies identified by the host parser.
enum WebChatElement {
    case ignore, container, composer, editor, body
    case speaker(String)
}

protocol WebChatParser {
    static var activeActions: Set<String> { get }
    static func identify(_ node: Node, labels: () -> [String]) -> WebChatElement
    static func panes(in window: Node) -> [WebChatPane]
    static func transcript(_ turns: [Transcript.Blocks], streaming: Bool, pane: ChatPane) -> Transcript
}

/// A visible session can be the editor's chat, a tab, or one of several
/// workspace panes. The composer can be outside the scroll view entirely.
struct WebChatPane {
    let viewport: String
    var container: String
    var column: String?
    var header: String?
    var jumpOverlay: String?
    var gutterControls = [String]()
    var topInset: CGFloat = 0
    var footer: String?
    var editors = [String]()
    var streaming = false
    var stickyPrompts = [String: String]()
    var completedReplies = Set<String>()
    var turns = [Transcript.Blocks]()
    var clips = [String: String]()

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
