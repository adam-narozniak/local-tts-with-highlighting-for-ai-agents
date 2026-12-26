import Foundation

/// Xcode 27 renders one native SwiftUI list per Coding Assistant editor.
/// The same editor can contain a separate artifact view. Only the list
/// beside the attachment picker, prompt editor and send control is a chat.
enum XcodeChat {
    struct Pane {
        let viewport: Node
        let list: Node
        let jumpID: String?
        let streaming: Bool
    }

    static func pane(in host: Node) -> Pane? {
        guard host.subrole == "AXHostingView",
              host.children.contains(where: { $0.role == "AXMenuButton" && $0.identifier == "paperclip" }),
              let submit = host.children.first(where: {
                  $0.role == "AXButton" && ["arrow.up", "stop.fill"].contains($0.identifier)
              }) else { return nil }
        let jump = host.children.first { $0.role == "AXButton" && $0.identifier == "chevron.down" }
        let scrolls = host.children.filter { $0.role == "AXScrollArea" }
        let lists = scrolls.flatMap { viewport in
            viewport.children.compactMap { list -> Pane? in
                guard list.role == "AXOpaqueProviderGroup", list.subrole == "AXOpaqueProviderList" else { return nil }
                return Pane(viewport: viewport, list: list, jumpID: jump?.id, streaming: submit.identifier == "stop.fill")
            }
        }
        guard lists.count == 1, let chat = lists.first, scrolls.contains(where: {
            $0.id != chat.viewport.id && $0.children.contains { $0.role == "AXUnknown" }
        }) else { return nil }
        return chat
    }

    /// The prompt has its own context menu in addition to the selectable
    /// text menu. Dates and durations expose only AXScrollToVisible.
    static func speaker(actions: [String]) -> ChatRole? {
        // Opening a menu adds AXShowMenu and AXPress to duration labels.
        guard !actions.contains("AXPress") else { return nil }
        return switch actions.count(where: { $0 == "AXShowMenu" }) {
        case 2: .user
        case 1: .assistant
        default: nil
        }
    }

    /// A single answer can alternate between selectable paragraphs, code
    /// cards and tables. Its first part can be rebuilt while streaming.
    static func turns(_ parts: [(ChatRole, Node)], continuing previous: [Transcript.Blocks] = [])
        -> [Transcript.Blocks] {
        var result = [Transcript.Blocks]()
        for (role, part) in parts {
            // The animated paragraph may be empty in AX for one scan
            // while a later code card already exposes its entire label.
            if part.role == "AXStaticText" && part.text.isEmpty { break }
            if role == .user {
                result.append(.init(id: part.id, role: .user, content: [part]))
            } else if let last = result.last, last.role == .assistant {
                result[result.count - 1].content.append(part)
            } else {
                let key = result.last.map { $0.id + ":reply" } ?? part.id
                result.append(.init(id: key, role: .assistant, content: [part]))
            }
        }
        // A recycled text view cannot take an ID already assigned by
        // another mounted prompt. Only one previous reply may match.
        var claimed = Set(result.map(\.id))
        for index in result.indices where result[index].role == .assistant {
            let current = result[index]
            let sameID = previous.contains { $0.id == current.id }
            let matches = previous.compactMap { prior -> (Transcript.Blocks, Int)? in
                guard prior.role == .assistant, sameID ? prior.id == current.id : !claimed.contains(prior.id),
                      let offset = overlap(prior.content, current.content) else { return nil }
                return (prior, offset)
            }
            guard matches.count == 1, let (prior, offset) = matches.first else { continue }
            claimed.insert(prior.id)
            let prefix = index == 0 ? prior.content.prefix(offset) : []
            result[index] = .init(id: prior.id, role: .assistant, content: prefix + current.content)
        }
        return result
    }

    /// The prompt and opening paragraph can both be recreated on scroll.
    /// Require one consistent shift across surviving sources. When neither
    /// opening survives, require at least two adjacent parts as evidence.
    private static func overlap(_ prior: [Node], _ current: [Node]) -> Int? {
        var positions = [String: Int]()
        for (i, part) in prior.enumerated() { positions[part.id] = i }
        var shift: Int?
        var last: Int?
        var anchored = false
        for (j, part) in current.enumerated() {
            guard let i = positions[part.id] else { continue }
            let old = prior[i]
            guard old.role == part.role, old.subrole == part.subrole,
                  part.text.utf16.starts(with: old.text.utf16),
                  shift == nil || shift == i - j else { return nil }
            shift = i - j
            if i == 0 || j == 0 || last == j - 1 { anchored = true }
            last = j
        }
        guard anchored, let shift else { return nil }
        return max(0, shift)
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
