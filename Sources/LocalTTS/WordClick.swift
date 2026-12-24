import AppKit

enum SeekGesture: String, CaseIterable {
    case off = "Off", click = "Single click", option = "Option-click", command = "Command-click", shift = "Shift-click"

    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = flags.intersection([.option, .command, .control, .shift])
        switch self {
        case .off: return false
        case .click: return modifiers.isEmpty
        case .option: return modifiers == .option
        case .command: return modifiers == .command
        case .shift: return modifiers == .shift
        }
    }
}

/// A press may become a drag to select text. Decide only on release and
/// remember movement away from the word even if the pointer returns to it.
struct WordClick {
    private var down: CGPoint?

    mutating func receive(_ event: NSEvent, gesture: SeekGesture) -> CGPoint? {
        guard let point = event.cgEvent?.location else { down = nil; return nil }
        if event.type == .leftMouseDown {
            down = event.clickCount == 1 && gesture.matches(event.modifierFlags) ? point : nil
            return nil
        }
        guard let start = down else { return nil }
        // Allow small trackpad movements without treating a drag as a click.
        if hypot(point.x - start.x, point.y - start.y) > 3 {
            down = nil
            return nil
        }
        guard event.type == .leftMouseUp else { return nil }
        down = nil
        return start
    }
}
