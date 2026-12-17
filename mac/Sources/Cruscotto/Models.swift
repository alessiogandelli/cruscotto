import Foundation

// MARK: - Machine info

struct Info: Decodable {
    let hostname: String?
    let model: String?
    let cpu: String?
    let cores: Int?
    let memTotal: Double?
    let macos: String?
    let kernel: String?
    let cpuTiers: [CpuTierInfo]?
    let macmon: Bool?

    var displayName: String {
        let name = (hostname ?? "Mac").replacingOccurrences(of: ".local", with: "")
        return name.isEmpty ? "Mac" : name
    }
}

struct CpuTierInfo: Decodable {
    let label: String
    let cores: Int
}

// MARK: - Live sample

struct NowResponse: Decodable {
    let sample: Sample?
    let errors: [String: String]?
    let interval: Int?
    let sampleCount: Int?
    let startedAt: Double?
    let serverTime: Double?
}

struct SampleModel: Decodable {
    let name: String?
    let bytes: Double?
}

struct CoreSample: Decodable {
    let tier: String?
    let id: Int?
    let pct: Double?
    let freqMhz: Double?
}

struct VolumeInfo: Decodable {
    let mount: String?
    let label: String?
    let total: Double?
    let used: Double?
    let free: Double?
    let percent: Double?
}

/// Every metric is optional on purpose: the collector leaves a value out when
/// the underlying tool fails, and the UI shows "—" rather than a fake zero.
struct Sample: Decodable {
    let ts: Double?
    let cpuUser: Double?
    let cpuSys: Double?
    let cpuBusy: Double?
    let cpuIdle: Double?
    let load1: Double?
    let load5: Double?
    let load15: Double?
    let cpuTemp: Double?
    let gpuTemp: Double?
    let powerWall: Double?
    let powerCpu: Double?
    let powerGpu: Double?
    let powerRam: Double?
    let powerSource: String?
    let batteryPct: Double?
    let fanRpm: Double?
    let fanMax: Double?
    let gpuUsagePct: Double?
    let gpuMemUsed: Double?
    let ramUsed: Double?
    let memTotal: Double?
    let memFree: Double?
    let memActive: Double?
    let memInactive: Double?
    let memWired: Double?
    let memCompressed: Double?
    let memPressure: Double?
    let pressureLevel: Int?
    let memModel: Double?
    let memAgents: Double?
    let memSystem: Double?
    let memApp: Double?
    let memOther: Double?
    let memUnattributed: Double?
    let swapTotal: Double?
    let swapUsed: Double?
    let diskTotal: Double?
    let diskUsed: Double?
    let diskFree: Double?
    let diskIoMbs: Double?
    let netIn: Double?
    let netOut: Double?
    let netInRate: Double?
    let netOutRate: Double?
    let pcpuAvg: Double?
    let ecpuAvg: Double?
    let uptimeS: Double?
    let cores: [CoreSample]?
    let volumes: [VolumeInfo]?
    let processes: [ProcessEntry]?
    let ramProcesses: [ProcessEntry]?
    let model: SampleModel?
}

// MARK: - Processes

struct ProcessEntry: Decodable, Identifiable {
    let pid: Int
    let ppid: Int?
    let name: String
    let path: String?
    let user: String?
    let state: String?
    let elapsedS: Double?
    let cpuPct: Double?
    let memPct: Double?
    let rss: Double?
    let vsz: Double?
    let category: String?
    let bytes: Double?
    let measured: String?

    var id: Int { pid }

    var userValue: String { user ?? "" }
    var stateValue: String { state ?? "" }
    var categoryValue: String { category ?? "" }
    var cpuValue: Double { cpuPct ?? -1 }
    var memoryValue: Double { bytes ?? -1 }
    var uptimeValue: Double { elapsedS ?? -1 }
}

struct ChildProcess: Decodable, Identifiable {
    let pid: Int
    let name: String
    var id: Int { pid }
}

struct ProcessDetail: Decodable {
    let pid: Int
    let ppid: Int?
    let parent: String?
    let name: String
    let path: String?
    let command: String?
    let user: String?
    let state: String?
    let category: String?
    let elapsedS: Double?
    let started: String?
    let cpuPct: Double?
    let memPct: Double?
    let rss: Double?
    let vsz: Double?
    let bytes: Double?
    let measured: String?
    let children: [ChildProcess]?
    let ports: [String]?
    let portsAvailable: Bool?
}

struct ProcessCategory: Decodable, Identifiable {
    let id: String
    let label: String
}

struct ProcessesResponse: Decodable {
    let processes: [ProcessEntry]
    let total: Int?
    let offset: Int?
    let limit: Int?
    let sort: String?
    let order: String?
    let categories: [ProcessCategory]?
    let generatedAt: Double?
}

// MARK: - Services

struct ServiceEntry: Decodable, Identifiable {
    let id: String
    let name: String
    let status: String
    let detail: String?
    let source: String?
    let pid: Int?
    let cpuPct: Double?
    let memBytes: Double?
    let uptimeS: Double?
    let lastChangeTs: Double?
}

struct ServicesResponse: Decodable {
    let services: [ServiceEntry]
    let generatedAt: Double?
    let counts: [String: Int]?
}

// MARK: - History

struct HistoryResponse: Decodable {
    let interval: Int?
    let oldestTs: Double?
    let series: HistorySeries
}

/// The server returns a dictionary of parallel arrays: `ts` plus one array per
/// field, with nulls where a metric was unavailable. Keeping it dynamic means a
/// new field on the server does not require a new Swift struct.
struct HistorySeries: Decodable {
    let ts: [Double]
    let values: [String: [Double?]]

    init(ts: [Double], values: [String: [Double?]]) {
        self.ts = ts
        self.values = values
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: [Double?]].self)
        self.values = raw
        self.ts = (raw["ts"] ?? []).compactMap { $0 }
    }

    func series(_ key: String) -> [Double?] { values[key] ?? [] }

    func latest(_ key: String) -> Double? {
        series(key).reversed().first { $0?.isFinite == true } ?? nil
    }

    var isEmpty: Bool { ts.isEmpty || values.isEmpty }

    /// Keep only the points inside the selected window, like sliceSeries().
    func sliced(to seconds: Double) -> HistorySeries {
        guard let end = ts.last else { return self }
        let cutoff = end - seconds * 1000
        guard let start = ts.firstIndex(where: { $0 >= cutoff }) else { return self }
        guard start > 0 else { return self }
        var out = values
        for (key, array) in out {
            if array.count == ts.count {
                out[key] = Array(array[start...])
            }
        }
        return HistorySeries(ts: Array(ts[start...]), values: out)
    }

    /// Evenly spaced subset for rendering. Keeps the last point.
    func sampled(maxPoints: Int = 240) -> HistorySeries {
        guard ts.count > maxPoints, maxPoints > 2 else { return self }
        let step = Double(ts.count - 1) / Double(maxPoints - 1)
        let indexes = (0..<maxPoints).map { Int((Double($0) * step).rounded()) }
        var out: [String: [Double?]] = [:]
        for (key, array) in values where array.count == ts.count {
            out[key] = indexes.map { array[$0] }
        }
        return HistorySeries(ts: indexes.map { ts[$0] }, values: out)
    }

    func points(_ key: String) -> [(date: Date, value: Double)] {
        let array = series(key)
        guard array.count == ts.count else { return [] }
        var out: [(Date, Double)] = []
        out.reserveCapacity(ts.count)
        for index in ts.indices {
            guard let value = array[index], value.isFinite else { continue }
            out.append((Date(timeIntervalSince1970: ts[index] / 1000), value))
        }
        return out
    }

    static let empty = HistorySeries(ts: [], values: [:])
}

// MARK: - Navigation

enum AppView: String, CaseIterable, Identifiable {
    case overview
    case ai
    case resources
    case processes
    case infra
    case services
    case playground
    case images
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .ai: return "AI & Workloads"
        case .resources: return "Resources"
        case .processes: return "Processes"
        case .infra: return "Storage & Network"
        case .services: return "Services"
        case .playground: return "Playground"
        case .images: return "Images"
        case .history: return "History & Diagnostics"
        }
    }

    var subtitle: String {
        switch self {
        case .overview: return "Live health of the machine at a glance"
        case .ai: return "What the local models are doing"
        case .resources: return "CPU, memory, GPU, thermals and power in detail"
        case .processes: return "Every process, with real CPU, footprint and ownership"
        case .infra: return "Volumes, interfaces and where TCP traffic goes"
        case .services: return "launchd agents, brew services and tracked processes"
        case .playground: return "Plain chat with a local model — the machine diagnostics context is not sent"
        case .images: return "Generate and manage images with the local image engine"
        case .history: return "Peaks, events and what ran at each peak"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .ai: return "cpu"
        case .resources: return "waveform.path.ecg"
        case .processes: return "list.bullet.rectangle"
        case .infra: return "internaldrive"
        case .services: return "shippingbox"
        case .playground: return "bubble.left.and.bubble.right"
        case .images: return "photo.on.rectangle"
        case .history: return "clock.arrow.circlepath"
        }
    }

}

// MARK: - Ranges

struct TimeRange: Identifiable, Hashable {
    let seconds: Int
    let label: String

    var id: Int { seconds }

    var title: String {
        switch seconds {
        case 300: return "Last 5 Minutes"
        case 1800: return "Last 30 Minutes"
        case 3600: return "Last Hour"
        case 21600: return "Last 6 Hours"
        case 86400: return "Last 24 Hours"
        default: return Fmt.rangeLabel(seconds)
        }
    }

    static let all: [TimeRange] = [
        TimeRange(seconds: 300, label: "5m"),
        TimeRange(seconds: 1800, label: "30m"),
        TimeRange(seconds: 3600, label: "1h"),
        TimeRange(seconds: 21600, label: "6h"),
        TimeRange(seconds: 86400, label: "24h"),
    ]

    static func title(for seconds: Int) -> String {
        all.first { $0.seconds == seconds }?.title ?? Fmt.rangeLabel(seconds)
    }

    /// The server keeps seconds*2 and the view trims to the chosen window.
    static func historySeconds(for seconds: Int) -> Int {
        min(86400, max(seconds, seconds * 2))
    }
}
