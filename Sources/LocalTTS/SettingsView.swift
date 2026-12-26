import AVFAudio
import ReaderCore
import SwiftUI

struct SettingsView: View {
    enum Page: String, CaseIterable {
        case reading = "Reading", highlights = "Highlighting", tables = "Tables",
             shortcuts = "Shortcuts", about = "About"
    }

    @Bindable var model: AppModel
    @State var page: Page = .reading

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 22).padding(.vertical, 12)
            Form {
                switch page {
                case .reading:
                    reading
                case .highlights:
                    HighlightSettings(model: model)
                case .tables:
                    tableSettings
                case .shortcuts:
                    ShortcutSettings(shortcuts: model.shortcuts)
                    Section {
                        Picker("Jump to word", selection: $model.seekGesture) {
                            ForEach(SeekGesture.allCases, id: \.self) { Text($0.rawValue) }
                        }
                    } footer: {
                        Text("Jump to a word and play from there, even when paused.")
                    }
                case .about:
                    AboutSettings(updates: model.updates)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 520, height: 568)
    }

    @ViewBuilder private var reading: some View {
        @Bindable var player = model.player
        Section("Speech") {
            VoicePicker(player: player)
            LabeledContent("Reading speed") {
                Stepper(model.speedLabel) { model.stepSpeed(1) } onDecrement: { model.stepSpeed(-1) }
                    .monospacedDigit()
                Button("Reset") { player.rate = 1 }
                    .disabled(player.rate == 1)
            }
            LabeledContent("Speed step") {
                Stepper(String(format: "%.2fx", Double(model.speedStep) / 100),
                        value: $model.speedStep, in: 1...50).monospacedDigit()
            }
            if player.usesKokoro {
                Toggle("Shorten pauses between sentences", isOn: $player.shortPauses)
            }
        }
        Section("ChatGPT, Antigravity and Hermes Agent") {
            Toggle("Show play buttons beside messages", isOn: $model.showButtons)
            Toggle("Follow the spoken word", isOn: $model.autoFollow)
            Picker("Read conversation", selection: $model.speakers) {
                ForEach(Speakers.allCases, id: \.self) { Text($0.rawValue) }
            }
            Picker("Code blocks", selection: $model.policy) {
                ForEach(CodePolicy.allCases, id: \.self) { Text($0.rawValue) }
            }
        }
    }

    @ViewBuilder private var tableSettings: some View {
        Section {
            Toggle("Repeat column names per row", isOn: $model.tables.repeatColumnNames)
            Toggle("Announce row numbers", isOn: $model.tables.announceRowNumbers)
            Toggle("Announce table size", isOn: $model.tables.announceSize)
        } header: {
            Text("Table reading")
        } footer: {
            Text("Column names are read once at the start. Changes apply to the next reading.")
        }
        Section("Example") {
            let layout = TableExample(options: model.tables)
            Grid(alignment: .leading, horizontalSpacing: 70, verticalSpacing: 6) {
                GridRow { Text("City"); Text("Season") }.bold()
                GridRow { Text("Kyoto"); Text("Spring") }
                GridRow { Text("Oslo"); Text("Winter") }
            }
            Text(layout.spokenText).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Generate the example with the same narration path as a captured table.
private struct TableExample {
    let spokenText: String

    init(options: TableOptions) {
        let input = "City\nSeason\nKyoto\nSpring\nOslo\nWinter"
        func cell(_ value: String) -> NSRange { (input as NSString).range(of: value) }
        let layout = TableLayout(headers: [cell("City"), cell("Season")],
                                 rows: [[cell("Kyoto"), cell("Spring")], [cell("Oslo"), cell("Winter")]])
        let example = Passage(id: "example", text: input, tables: [layout].compactMap { $0 })
        spokenText = Reading([example], policy: .read, tables: options).text
    }
}

private struct VoicePicker: View {
    @Bindable var player: Player

    var body: some View {
        Picker("Voice", selection: $player.voice) {
            ForEach(["en-US", "en-GB"], id: \.self) { locale in
                Section(locale == "en-US" ? "Kokoro · American" : "Kokoro · British") {
                    ForEach(player.voices.filter { $0.language == locale }) { voice in
                        Text(voice.name).tag(voice.id)
                    }
                }
            }
            Section("Mac voices") {
                Text("Default English").tag("")
                ForEach(SystemSpeech.voices, id: \.identifier) { voice in
                    Text("\(voice.name) · \(voice.language)").tag(voice.identifier)
                }
            }
        }
    }
}

private struct HighlightSettings: View {
    @Bindable var model: AppModel

    var body: some View {
        Section("In chats") {
            Toggle("Highlight the spoken words", isOn: $model.inChat)
            Toggle("Show frame around current word", isOn: $model.highlight.frame)
        }
        Section {
            picker("Sentence highlight", \.sentence)
            picker("Word highlight", \.word)
            Toggle("Use custom word text color", isOn: $model.highlight.customWordText)
            if model.highlight.customWordText || model.highlight.frame {
                picker(model.highlight.customWordText ? "Word text" : "Frame color", \.text)
            }
            Button("Restore default colors") {
                let defaults = HighlightStyle()
                model.highlight.sentence = defaults.sentence
                model.highlight.word = defaults.word
                model.highlight.text = defaults.text
            }
        } header: {
            Text("Colors")
        } footer: {
            if model.highlight.customWordText {
                Text("Custom text color redraws the word and may change its alignment.")
            }
        }
        Section("Preview") {
            let style = model.highlight
            let sentence = Color(rgb: style.sentence).opacity(HighlightStyle.sentenceOpacity)
            let word = Color(rgb: style.word)
            HStack(spacing: 0) {
                Text("Follow each ").padding(.vertical, 2).overlay(sentence)
                Text("word").padding(2)
                    .foregroundStyle(style.customWordText ? Color(rgb: style.text) : .primary)
                    .background(style.customWordText ? word : .clear)
                    .overlay(word.opacity(style.customWordText ? 0 : HighlightStyle.wordOpacity))
                    .clipShape(.rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(rgb: style.text),
                            lineWidth: style.frame ? 1 : 0))
                Text(" as you listen.").padding(.vertical, 2).overlay(sentence)
            }
            .font(.system(size: 16))
            .clipShape(.rect(cornerRadius: 4))
        }
    }

    private func picker(_ name: String, _ key: WritableKeyPath<HighlightStyle, UInt32>) -> some View {
        ColorPicker(name, selection: Binding(
            get: { Color(rgb: model.highlight[keyPath: key]) },
            set: { if let value = NSColor($0).rgb { model.highlight[keyPath: key] = value } }
        ), supportsOpacity: false)
    }
}

private struct AboutSettings: View {
    @Bindable var updates: AppUpdates

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $updates.automaticallyChecksForUpdates)
            Toggle("Download updates automatically", isOn: $updates.automaticallyDownloadsUpdates)
                .disabled(!updates.automaticallyChecksForUpdates)
            LabeledContent {
                Button(updates.availableVersion == nil ? "Check for Updates…" : "Install Update…") {
                    updates.checkForUpdates()
                }
                .disabled(!updates.isConfigured || !updates.canCheckForUpdates)
            } label: {
                if let available = updates.availableVersion {
                    Text("Version \(available) is available.")
                } else if !updates.isConfigured {
                    Text("Automatic updates are enabled in signed releases.")
                } else if updates.automaticallyChecksForUpdates {
                    Text("Checks for signed updates on GitHub.")
                } else {
                    Text("Automatic update checks are off.")
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Speech generation always runs 100% offline on this Mac. Only update checks contact GitHub.")
        }
        Section("Local TTS") {
            LabeledContent("Version", value: updates.version.display)
            LabeledContent("License", value: "GPL-3.0-or-later")
            if let license = updates.bundledDocumentURL(named: "LICENSE.txt") {
                Button("Open License") { NSWorkspace.shared.open(license) }
            }
            if let source = updates.bundledDocumentURL(named: "Kokoro/licenses/SOURCE.txt") {
                Button("Open Source & Provenance") { NSWorkspace.shared.open(source) }
            }
            if let notices = updates.bundledDocumentURL(named: "THIRD-PARTY-NOTICES.txt") {
                Button("Open Third-Party Notices") { NSWorkspace.shared.open(notices) }
            }
        }
    }
}
