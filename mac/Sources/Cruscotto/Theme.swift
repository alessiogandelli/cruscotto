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

/// Design tokens ported from web/css/app.css so the native window keeps the
/// same identity as the browser dashboard.
enum Theme {
    static let bg = Color(hex: 0x111318)
    static let deep = Color(hex: 0x0D1015)
    static let surface = Color(hex: 0x191D26)
    static let elevated = Color(hex: 0x202633)
    static let elevated2 = Color(hex: 0x262D3B)
    static let border = Color(hex: 0x2A3040)
    static let borderSoft = Color(hex: 0x222836)
    static let track = Color(hex: 0x0C0F14)

    static let text = Color(hex: 0xE7EBF2)
    static let text2 = Color(hex: 0xC4CAD6)
    static let muted = Color(hex: 0x8B93A5)
    static let muted2 = Color(hex: 0x667086)

    static let primary = Color(hex: 0x64A6FF)
    static let success = Color(hex: 0x39C99A)
    static let warning = Color(hex: 0xF5B84B)
    static let critical = Color(hex: 0xF06B78)
    static let purple = Color(hex: 0xA78BFA)
    static let pink = Color(hex: 0xF472B6)
    static let cyan = Color(hex: 0x5DD8E8)

    static func soft(_ color: Color) -> Color { color.opacity(0.12) }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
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
