import AppKit
import Carbon.HIToolbox
import Observation

/// An opt-in shortcut is stored by physical key and modifiers. Keep the key's
/// name from the recording keyboard layout for display in menus and settings.
private struct Chord: Codable {
    let code: UInt16
    let modifiers: UInt32
    let key: String

    private static let flags: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
    ]

    var label: String {
        Self.flags.compactMap { modifiers & UInt32($0.1) != 0 ? $0.2 : nil }.joined() + key
    }

    var valid: Bool {
        modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 &&
            modifiers & ~UInt32(controlKey | optionKey | cmdKey | shiftKey) == 0 &&
            !key.isEmpty && code != kVK_Escape
    }

    func matches(_ other: Chord) -> Bool { code == other.code && modifiers == other.modifiers }

    @MainActor init?(_ event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        code = event.keyCode
        modifiers = Self.flags.reduce(0) { result, flag in
            event.modifierFlags.contains(flag.0) ? result | UInt32(flag.1) : result
        }
        switch Int(code) {
        case kVK_Space: key = "Space"
        case kVK_Tab: key = "⇥"
        case kVK_Return, kVK_ANSI_KeypadEnter: key = "↩"
        case kVK_Delete: key = "⌫"
        case kVK_ForwardDelete: key = "⌦"
        case kVK_LeftArrow: key = "←"
        case kVK_RightArrow: key = "→"
        case kVK_UpArrow: key = "↑"
        case kVK_DownArrow: key = "↓"
        case kVK_Home: key = "↖"
        case kVK_End: key = "↘"
        case kVK_PageUp: key = "⇞"
        case kVK_PageDown: key = "⇟"
        default:
            if let special = event.specialKey?.rawValue,
               (NSEvent.SpecialKey.f1.rawValue...NSEvent.SpecialKey.f20.rawValue).contains(special) {
                key = "F\(special - NSEvent.SpecialKey.f1.rawValue + 1)"
            } else {
                guard let name = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers,
                      name.count == 1, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                key = name.uppercased()
            }
        }
        guard valid else { return nil }
    }
}

@Observable @MainActor
final class Shortcuts {
    enum Action: String, CaseIterable {
        case latest, selection, toggle, stop, faster, slower, reset

        var title: String {
            switch self {
            case .latest: "Read latest reply"
            case .selection: "Read selection"
            case .toggle: "Play or pause"
            case .stop: "Stop"
            case .faster: "Increase speed"
            case .slower: "Decrease speed"
            case .reset: "Reset speed"
            }
        }
    }

    // Previously "shortcuts" defaulted to true and used fixed bindings. It
    // must not act as consent to register a shortcut after an upgrade.
    private static let optIn = "customShortcutsEnabled"
    private static let storage = "customShortcutBindings"
    private let defaults: UserDefaults
    private var bindings: [Action: Chord] = [:]
    private var active = false
    private(set) var unavailable: Set<Action> = []
    var perform: (Action) -> Void = { _ in }
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.optIn)
            synchronize()
        }
    }
    var recording: Action? { didSet { synchronize() } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.optIn)
        guard let data = defaults.data(forKey: Self.storage),
              let saved = try? JSONDecoder().decode([String: Chord].self, from: data) else { return }
        for action in Action.allCases {
            if let chord = saved[action.rawValue], chord.valid,
               !bindings.values.contains(where: { $0.matches(chord) }) {
                bindings[action] = chord
            }
        }
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        synchronize()
    }

    func assignment(for action: Action) -> String? { bindings[action]?.label }

    func label(for action: Action) -> String {
        guard enabled, !unavailable.contains(action) else { return "" }
        return assignment(for: action) ?? ""
    }

    /// Keep the previous binding when a recording is invalid or duplicates
    /// another action. No shortcut is ever enabled by the act of recording.
    func assign(_ event: NSEvent, to action: Action) -> String? {
        guard let chord = Chord(event) else { return "Include Command, Control or Option with a key." }
        if let taken = bindings.first(where: { $0.key != action && $0.value.matches(chord) }) {
            return "\(chord.label) is assigned to “\(taken.key.title)”."
        }
        save(chord, for: action)
        return nil
    }

    func clear(_ action: Action) { save(nil, for: action) }

    private func save(_ chord: Chord?, for action: Action) {
        bindings[action] = chord
        unavailable.remove(action)
        let saved = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.storage)
        synchronize()
    }

    private nonisolated static let signature: OSType = 0x4C545453 // LTTS
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var keys: [UInt32: (Action, EventHotKeyRef)] = [:]
    @ObservationIgnored private var nextID: UInt32 = 0

    isolated deinit { unregister() }

    private func unregister() {
        for (_, key) in keys.values { UnregisterEventHotKey(key) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    /// Only held while a configured shortcut is eligible to fire. Suspending
    /// registration lets the settings recorder capture an existing binding.
    private func synchronize() {
        unregister()
        guard enabled, active, recording == nil, !bindings.isEmpty else { return }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        unavailable = Set(bindings.keys)
        guard InstallEventHandler(target, Self.handle, 1, &type, context, &handler) == noErr else { return }

        for (action, chord) in bindings {
            // A queued event from an earlier registration can't fire a new binding.
            nextID &+= 1
            let id = EventHotKeyID(signature: Self.signature, id: nextID)
            var key: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(chord.code), chord.modifiers, id, target,
                                             UInt32(kEventHotKeyExclusive), &key)
            if status == noErr, let key {
                keys[id.id] = (action, key)
                unavailable.remove(action)
            }
        }
    }

    private nonisolated static let handle: EventHandlerUPP = { _, event, context in
        var id = EventHotKeyID()
        guard let context,
              GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == Shortcuts.signature
        else { return OSStatus(eventNotHandledErr) }

        let shortcuts = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
        return MainActor.assumeIsolated {
            guard let (action, _) = shortcuts.keys[id.id] else { return OSStatus(eventNotHandledErr) }
            shortcuts.perform(action)
            return noErr
        }
    }
}
