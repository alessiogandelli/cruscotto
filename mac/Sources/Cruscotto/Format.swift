import Foundation
import SwiftUI

/// Port of web/js/format.js. Every formatter returns "—" for a missing value
/// instead of inventing a zero.
enum Fmt {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func number(_ value: Double?, digits: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.\(digits)f", locale: posix, arguments: [value])
    }

    static func integer(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.0f", locale: posix, arguments: [value])
    }

    static func pct(_ value: Double?, digits: Int = 1) -> String {
        guard let value, value.isFinite else { return "—" }
        return number(value, digits: digits) + "%"
    }

    static func temp(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return integer(value) + " °C"
    }

    static func watt(_ value: Double?, digits: Int = 1) -> String {
        guard let value, value.isFinite else { return "—" }
        return number(value, digits: digits) + " W"
    }

    private static let byteUnits = ["B", "KB", "MB", "GB", "TB", "PB"]

    static func bytesParts(_ value: Double?, digits: Int = 1) -> (value: String, unit: String) {
        guard let value, value.isFinite else { return ("—", "") }
        var number = value
        var index = 0
        while abs(number) >= 1024 && index < byteUnits.count - 1 {
            number /= 1024
            index += 1
        }
        let fixed: String
        if index == 0 {
            fixed = String(format: "%.0f", locale: posix, arguments: [number])
        } else {
            fixed = String(format: "%.\(number >= 100 ? 0 : digits)f", locale: posix, arguments: [number])
        }
        return (fixed, byteUnits[index])
    }

    static func bytes(_ value: Double?, digits: Int = 1) -> String {
        let parts = bytesParts(value, digits: digits)
        return parts.unit.isEmpty ? parts.value : "\(parts.value) \(parts.unit)"
    }

    static func rateParts(_ value: Double?, digits: Int = 1) -> (value: String, unit: String) {
        let parts = bytesParts(value, digits: digits)
        return (parts.value, parts.unit.isEmpty ? "" : "\(parts.unit)/s")
    }

    static func rate(_ value: Double?, digits: Int = 1) -> String {
        let parts = rateParts(value, digits: digits)
        return parts.unit.isEmpty ? parts.value : "\(parts.value) \(parts.unit)"
    }

    /// Compact axis labels: 1.2K, 340M, 2.1G.
    static func axisBytes(_ value: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var size = abs(value)
        var index = 0
        while size >= 1024 && index < units.count - 1 {
            size /= 1024
            index += 1
        }
        let rounded = (size * 10).rounded() / 10
        let text = rounded == rounded.rounded()
            ? String(format: "%.0f", locale: posix, arguments: [rounded])
            : String(format: "%.1f", locale: posix, arguments: [rounded])
        return text + units[index]
    }

    static func uptime(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "—" }
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "—" }
        let total = max(0, Int(seconds))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(total % 60)s" }
        if total < 86400 { return "\(total / 3600)h \((total % 3600) / 60)m" }
        return "\(total / 86400)d \((total % 86400) / 3600)h"
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let hmFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "dd MMM HH:mm"
        return formatter
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func clock(_ date: Date?) -> String {
        guard let date else { return "—" }
        return clockFormatter.string(from: date)
    }

    static func hhmm(_ date: Date) -> String { hmFormatter.string(from: date) }

    static func dateTime(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dateTimeFormatter.string(from: date)
    }

    static func dateTime(_ iso: String?) -> String {
        guard let iso else { return "—" }
        if let date = isoFormatter.date(from: iso) { return dateTimeFormatter.string(from: date) }
        return iso
    }

    static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let diff = max(0, now.timeIntervalSince(date))
        if diff < 10 { return "just now" }
        if diff < 60 { return "\(Int(diff))s ago" }
        if diff < 3600 { return "\(Int(diff / 60))m ago" }
        if diff < 86400 { return "\(Int(diff / 3600))h ago" }
        return "\(Int(diff / 86400))d ago"
    }

    static func rangeLabel(_ seconds: Int) -> String {
        switch seconds {
        case 300: return "5 min"
        case 1800: return "30 min"
        case 3600: return "1 hour"
        case 21600: return "6 hours"
        case 86400: return "24 hours"
        default: return "\(seconds)s"
        }
    }

    static func date(_ milliseconds: Double?) -> Date? {
        guard let milliseconds, milliseconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    static func titleCase(_ text: String) -> String {
        text.capitalized
    }
}

enum TrendDirection {
    case up, down, flat
}

struct Trend {
    /// Percentage change, signed.
    let change: Double
    let direction: TrendDirection

    var arrow: String {
        switch direction {
        case .up: return "▲"
        case .down: return "▼"
        case .flat: return "•"
        }
    }

    /// In this dashboard an increase is never good for CPU, memory, temperature,
    /// power or disk, so up is amber and down is green, exactly like the web CSS.
    var color: Color {
        switch direction {
        case .up: return Theme.warning
        case .down: return Theme.success
        case .flat: return Theme.muted
        }
    }
}

extension HistorySeries {
    /// Latest value against the value ~`seconds` earlier. Returns nil unless the
    /// series actually covers that window, so a trend is never shown for data
    /// that does not exist yet.
    func delta(_ key: String, seconds: Double = 300) -> Trend? {
        let values = series(key)
        guard ts.count > 1, values.count == ts.count,
              let end = ts.last, let start = ts.first,
              end - start >= seconds * 1000 else { return nil }
        let cutoff = end - seconds * 1000
        var previous: Double?
        for index in ts.indices where ts[index] >= cutoff {
            if let value = values[index], value.isFinite {
                previous = value
                break
            }
        }
        var current: Double?
        for index in ts.indices.reversed() {
            if let value = values[index], value.isFinite {
                current = value
                break
            }
        }
        guard let previous, let current, previous != 0 else { return nil }
        let change = ((current - previous) / abs(previous)) * 100
        guard change.isFinite else { return nil }
        let direction: TrendDirection = abs(change) < 0.5 ? .flat : (change > 0 ? .up : .down)
        return Trend(change: change, direction: direction)
    }
}
