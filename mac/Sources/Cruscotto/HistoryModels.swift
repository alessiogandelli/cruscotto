import Foundation

struct DiagnosticsResponse: Decodable {
    let seconds: Int?
    let samples: Int?
    let start: Double?
    let end: Double?
    let peaks: [DiagnosticPeak]
    let events: [DiagnosticEvent]
    let processSamples: [ProcessSamplePoint]?
}

struct DiagnosticPeak: Decodable, Identifiable {
    let key: String
    let label: String
    let unit: String?
    let value: Double?
    let ts: Double?
    let kind: String?
    let processes: PeakProcesses?

    var id: String { key }
}

/// `peaks[].processes` is a dictionary with `cpu` and `mem` arrays plus a
/// scalar `ts`, so it cannot be decoded as a plain dictionary of arrays.
struct PeakProcesses: Decodable {
    let cpu: [DiagProcess]?
    let mem: [DiagProcess]?

    private struct Key: CodingKey {
        var stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        var cpu: [DiagProcess]?
        var mem: [DiagProcess]?
        for key in container.allKeys {
            switch key.stringValue {
            case "cpu": cpu = try? container.decode([DiagProcess].self, forKey: key)
            case "mem": mem = try? container.decode([DiagProcess].self, forKey: key)
            default: break
            }
        }
        self.cpu = cpu
        self.mem = mem
    }
}

struct DiagProcess: Decodable, Identifiable {
    let pid: Int
    let name: String?
    let cpuPct: Double?
    let bytes: Double?

    var id: Int { pid }
}

struct DiagnosticEvent: Decodable, Identifiable {
    let ts: Double?
    let kind: String?
    let severity: String?
    let title: String?
    let detail: String?

    var id: String { "\(ts ?? 0)-\(title ?? "")" }
}

struct ProcessSamplePoint: Decodable {
    let ts: Double?
    let cpu: [DiagProcess]?
    let mem: [DiagProcess]?
}
