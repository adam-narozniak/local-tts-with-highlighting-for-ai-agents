import SwiftUI
import Carbon.HIToolbox

struct ShortcutSettings: View {
    @Bindable var shortcuts: Shortcuts
    @State private var keyCapture: Any?
    @State private var error: String?

    var body: some View {
        Section {
            Toggle("Enable keyboard shortcuts", isOn: $shortcuts.enabled)
            ForEach(Shortcuts.Action.allCases, id: \.self) { action in
                LabeledContent(action.title) {
                    if shortcuts.enabled && shortcuts.unavailable.contains(action) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).help("This shortcut is unavailable. Try a different one.")
                    }
                    let recording = shortcuts.recording == action
                    Button(recording ? "Press keys…" : shortcuts.assignment(for: action) ?? "Record") {
                        if recording { cancel() } else { record(action) }
                    }
                    .frame(minWidth: 96)
                    .accessibilityLabel("Record shortcut for \(action.title)")
                    Button { cancel(); shortcuts.clear(action) } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(shortcuts.assignment(for: action) == nil)
                    .accessibilityLabel("Clear shortcut for \(action.title)")
                }
            }
        } header: {
            Text("Keyboard shortcuts")
        } footer: {
            if let error {
                Text(error).foregroundStyle(.red)
            } else if shortcuts.recording != nil {
                Text("Press a key with Command, Control or Option. Escape cancels.")
            } else if shortcuts.enabled && !shortcuts.unavailable.isEmpty {
                Text("macOS couldn’t register the marked shortcuts. Try different keys.")
            } else {
                Text("Shortcuts work while ChatGPT, Antigravity or Hermes Agent is active or a reading is in progress.")
            }
        }
        .onDisappear { cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in cancel() }
    }

    private func record(_ action: Shortcuts.Action) {
        cancel()
        shortcuts.recording = action
        // This local monitor receives only events delivered to Local TTS,
        // and exists only while a user is actively recording a shortcut.
        keyCapture = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.isARepeat { return nil }
            if event.keyCode == kVK_Escape {
                cancel()
            } else if let problem = shortcuts.assign(event, to: action) {
                error = problem
            } else {
                cancel()
            }
            return nil
        }
    }

    private func cancel() {
        if let keyCapture { NSEvent.removeMonitor(keyCapture) }
        keyCapture = nil
        error = nil
        if shortcuts.recording != nil { shortcuts.recording = nil }
    }
}
