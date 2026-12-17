import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// Semantic design tokens. Every colour adapts to the system appearance, so
/// the app looks at home in Light and Dark mode instead of pinning darkAqua.
enum Theme {
    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    static let bg = adaptive(dark: 0x111318, light: 0xF2F2F7)
    static let deep = adaptive(dark: 0x0D1015, light: 0xFFFFFF)
    static let surface = adaptive(dark: 0x191D26, light: 0xFFFFFF)
    static let elevated = adaptive(dark: 0x202633, light: 0xE9E9EE)
    static let elevated2 = adaptive(dark: 0x262D3B, light: 0xDEDEE3)
    static let border = adaptive(dark: 0x2A3040, light: 0xD8D8DD)
    static let borderSoft = adaptive(dark: 0x222836, light: 0xE6E6EB)
    static let track = adaptive(dark: 0x0C0F14, light: 0xE3E3E8)

    static let text = adaptive(dark: 0xE7EBF2, light: 0x1D1D1F)
    static let text2 = adaptive(dark: 0xC4CAD6, light: 0x424245)
    static let muted = adaptive(dark: 0x96969C, light: 0x6E6E73)
    static let muted2 = adaptive(dark: 0x707077, light: 0x8E8E93)

    static let primary = adaptive(dark: 0x64A6FF, light: 0x007AFF)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let critical = Color(nsColor: .systemRed)
    static let purple = Color(nsColor: .systemPurple)
    static let pink = Color(nsColor: .systemPink)
    static let cyan = Color(nsColor: .systemTeal)
    static let gray = adaptive(dark: 0x8E8E93, light: 0x8E8E93)
    static let gray2 = adaptive(dark: 0x636366, light: 0xC7C7CC)

    /// Faint fill used for inactive chips and inline notes.
    static let subtleFill = Color.primary.opacity(0.045)

    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 6

    static func soft(_ color: Color) -> Color { color.opacity(0.12) }

    /// Metrics: tabular figures in the system font, like Activity Monitor.
    /// The name is kept for call-site compatibility; it is no longer monospaced.
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    /// True monospaced text, for code blocks, paths and shell commands.
    static func code(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func caption(_ size: CGFloat = 11, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

enum Tone {
    case ok, warn, crit, muted, neutral

    var color: Color {
        switch self {
        case .ok: return Theme.success
        case .warn: return Theme.warning
        case .crit: return Theme.critical
        case .muted: return Theme.muted2
        case .neutral: return Theme.primary
        }
    }

    var soft: Color { color.opacity(0.12) }

    static func from(level: Int) -> Tone {
        if level >= 2 { return .crit }
        if level == 1 { return .warn }
        return .ok
    }
}

extension View {
    /// Tabular digits everywhere a number can change size.
    func tabular() -> some View { self.monospacedDigit() }
}
