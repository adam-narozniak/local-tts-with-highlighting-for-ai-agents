import SwiftUI

/// The web extension uses the same three default sRGB colors. Keep the
/// original glyphs visible unless the user opts in to replacement lettering.
struct HighlightStyle: Codable, Equatable {
    static let sentenceOpacity = 0.46
    static let wordOpacity = 0.48

    var sentence: UInt32 = 0xfacc15
    var word: UInt32 = 0xea580c
    var text: UInt32 = 0xffffff
    var frame = false
    var customWordText = false

    init() {}

    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        sentence = try saved.decode(UInt32.self, forKey: .sentence)
        word = try saved.decode(UInt32.self, forKey: .word)
        text = try saved.decode(UInt32.self, forKey: .text)
        frame = try saved.decode(Bool.self, forKey: .frame)
        // Older settings still supply the colors and frame, but did not
        // offer the choice to keep the original text.
        customWordText = try saved.decodeIfPresent(Bool.self, forKey: .customWordText) ?? false
    }

    init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: "highlightStyle"),
           let saved = try? JSONDecoder().decode(Self.self, from: data) {
            self = saved
        } else if let legacy = defaults.string(forKey: "highlight") {
            // Previous releases persisted a preset only after an explicit change.
            let presets: [String: UInt32] = ["Jade": 0x058574, "Blue": 0x007aff, "Violet": 0xaf52de, "Amber": 0xff9500]
            if let value = presets[legacy] { word = value; sentence = value }
        }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "highlightStyle")
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var rgb: UInt32? {
        guard let color = usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((max(0, min(1, value)) * 255).rounded()) }
        return byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent)
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(nsColor: NSColor(rgb: rgb))
    }
}
