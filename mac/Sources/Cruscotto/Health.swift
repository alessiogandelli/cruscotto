import Foundation

struct HealthReason: Identifiable {
    let id = UUID()
    let severity: Int
    let text: String
}

struct Health {
    let level: Int
    let label: String
    let reasons: [HealthReason]

    var tone: Tone { Tone.from(level: level) }

    static let unknown = Health(
        level: 0,
        label: "Unknown",
        reasons: [HealthReason(severity: 1, text: "Waiting for the first sample")]
    )

    /// Port of web/js/health.js. The verdict is derived only from measured
    /// thresholds — there is no score.
    static func compute(sample: Sample?, info: Info?, errors: [String: String]) -> Health {
        guard let sample else { return .unknown }
        var reasons: [HealthReason] = []
        var level = 0
        func add(_ severity: Int, _ text: String) {
            reasons.append(HealthReason(severity: severity, text: text))
            level = max(level, severity)
        }

        if let pressure = sample.pressureLevel {
            if pressure >= 2 { add(2, "macOS memory pressure is critical") }
            else if pressure == 1 { add(1, "macOS memory pressure is elevated") }
        }

        if let ram = sample.memPressure {
            if ram >= 92 { add(2, "RAM at \(Fmt.number(ram, digits: 1))%") }
            else if ram >= 85 { add(1, "RAM at \(Fmt.number(ram, digits: 1))%") }
        }

        if let temp = sample.cpuTemp {
            if temp >= 95 { add(2, "CPU at \(Fmt.number(temp, digits: 0)) °C") }
            else if temp >= 85 { add(1, "CPU at \(Fmt.number(temp, digits: 0)) °C") }
        }

        if let busy = sample.cpuBusy, busy >= 90 {
            add(1, "CPU busy at \(Fmt.number(busy, digits: 0))%")
        }

        if let total = sample.diskTotal, let free = sample.diskFree, total > 0 {
            let freePct = (free / total) * 100
            if freePct < 5 { add(2, "Disk only \(Fmt.number(freePct, digits: 1))% free") }
            else if freePct < 10 { add(1, "Disk only \(Fmt.number(freePct, digits: 1))% free") }
        }

        if let total = sample.swapTotal, total > 0, let used = sample.swapUsed {
            let usedPct = (used / total) * 100
            if usedPct >= 90 { add(1, "Swap at \(Fmt.number(usedPct, digits: 0))%") }
        }

        let problemCount = errors.keys.filter { $0 != "collector" }.count
        if problemCount > 0 {
            add(1, "\(problemCount) metric\(problemCount > 1 ? "s" : "") unavailable")
        }

        if reasons.isEmpty {
            reasons.append(HealthReason(severity: 0, text: "All measured resources within nominal range"))
            if info?.macmon == false {
                reasons.append(HealthReason(severity: 1, text: "macmon is not installed: sensors unavailable"))
            }
        }

        let label: String
        switch level {
        case 2: label = "Critical"
        case 1: label = "Attention"
        default: label = "Nominal"
        }
        return Health(level: level, label: label, reasons: reasons)
    }
}
