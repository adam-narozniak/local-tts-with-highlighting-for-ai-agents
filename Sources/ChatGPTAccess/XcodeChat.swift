import Foundation

/// Xcode 27 renders one native SwiftUI list per Coding Assistant editor.
/// The same editor can contain a separate artifact view. Only the list
/// beside the attachment picker, prompt editor and send control is a chat.
enum XcodeChat {
    struct Pane {
        let viewport: Node
        let list: Node
        let streaming: Bool
    }

    static func pane(in host: Node) -> Pane? {
        guard host.subrole == "AXHostingView",
              host.children.contains(where: { $0.role == "AXMenuButton" && $0.identifier == "paperclip" }),
              let submit = host.children.first(where: {
                  $0.role == "AXButton" && ["arrow.up", "stop.fill"].contains($0.identifier)
              }) else { return nil }
        let scrolls = host.children.filter { $0.role == "AXScrollArea" }
        guard scrolls.contains(where: { $0.children.contains { $0.role == "AXUnknown" } }) else { return nil }
        let lists = scrolls.flatMap { viewport in
            viewport.children.compactMap { list -> Pane? in
                guard list.role == "AXOpaqueProviderGroup", list.subrole == "AXOpaqueProviderList" else { return nil }
                return Pane(viewport: viewport, list: list, streaming: submit.identifier == "stop.fill")
            }
        }
        return lists.count == 1 ? lists[0] : nil
    }

    /// The prompt has its own context menu in addition to the selectable
    /// text menu. Dates and durations expose only AXScrollToVisible.
    static func speaker(actions: [String]) -> ChatRole? {
        switch actions.count(where: { $0 == "AXShowMenu" }) {
        case 2: .user
        case 1: .assistant
        default: nil
        }
    }

    /// A single answer can alternate between selectable paragraphs, code
    /// cards and tables. Its first part can be rebuilt while streaming.
    static func turns(_ parts: [(ChatRole, Node)], continuing previous: Transcript.Blocks? = nil)
        -> [Transcript.Blocks] {
        var result = [Transcript.Blocks]()
        for (role, part) in parts {
            if role == .user {
                result.append(.init(id: part.id, role: .user, content: [part]))
            } else if let last = result.last, last.role == .assistant {
                result[result.count - 1].content.append(part)
            } else {
                let key = result.last.map { $0.id + ":reply" } ?? part.id
                result.append(.init(id: key, role: .assistant, content: [part]))
            }
        }
        // The list can unmount the prompt and then whole paragraphs while
        // a long reply grows. Keep the prefix only if this pane's first
        // mounted part is still the same source with the same text.
        if let previous, previous.role == .assistant, let first = result.first,
           first.role == .assistant, let head = first.content.first,
           let offset = previous.content.firstIndex(where: { $0.id == head.id }),
           head.text.utf16.starts(with: previous.content[offset].text.utf16) {
            result[0] = .init(id: previous.id, role: .assistant,
                              content: previous.content.prefix(offset) + first.content)
        }
        return result
    }

    static func links(in text: NSAttributedString) -> [NSRange] {
        var ranges = [NSRange]()
        text.enumerateAttribute(.init("AXLink"), in: NSRange(location: 0, length: text.length)) { link, range, _ in
            if link != nil { ranges.append(range) }
        }
        return ranges
    }

    /// A code card is a single clickable monospaced description. Small
    /// footer buttons and other actions must never become spoken labels.
    static func isCodeCard(_ label: NSAttributedString) -> Bool {
        guard label.length > 0,
              let font = label.attribute(.init("AXFont"), at: 0, effectiveRange: nil) as? [String: Any],
              let family = font["AXFontFamily"] as? String else { return false }
        return ["SF Mono", "Menlo", "Monaco"].contains(family)
    }
}
