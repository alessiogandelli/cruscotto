import Foundation

// MARK: - /api/storage

struct StorageResponse: Decodable {
    let volumes: [StorageVolume]
    let diskTotal: Double?
    let diskUsed: Double?
    let diskFree: Double?
    let diskIoMbs: Double?
    let swapTotal: Double?
    let swapUsed: Double?
    let generatedAt: Double?
}

struct StorageVolume: Decodable, Identifiable {
    let mount: String
    let label: String?
    let total: Double?
    let used: Double?
    let free: Double?
    let percent: Double?

    var id: String { mount }
}

// MARK: - /api/network

struct NetworkResponse: Decodable {
    let interfaces: [NetworkInterface]
    let tailscale: TailscaleState?
    let connections: ConnectionCounts?
    let rates: NetworkRates?
    let generatedAt: Double?
}

struct NetworkInterface: Decodable, Identifiable {
    let name: String
    let kind: String?
    let status: String?
    let inet: String?
    let inet6: String?
    let loopback: Bool?

    var id: String { name }
}

struct TailscaleState: Decodable {
    let available: Bool?
    let backendState: String?
    let version: String?
    let online: Bool?
    let ip: String?
    let dnsName: String?
    let tailnet: String?
    let magicDns: String?
    let relay: String?
    let peersTotal: Int?
    let peersOnline: Int?
    let peers: [TailscalePeer]?
}

struct TailscalePeer: Decodable, Identifiable {
    let hostname: String?
    let os: String?
    let online: Bool?
    let active: Bool?
    let ip: String?
    let relay: String?
    let exitNode: Bool?
    let lastSeen: String?

    var id: String { [ip, hostname].compactMap { $0 }.joined(separator: "-") }
}

struct ConnectionCounts: Decodable {
    let available: Bool?
    let established: Int?
    let listening: Int?
    let note: String?
}

struct NetworkRates: Decodable {
    let inBps: Double?
    let outBps: Double?
    let inTotal: Double?
    let outTotal: Double?
}

// MARK: - /api/traffic

struct TrafficResponse: Decodable {
    let ts: Double?
    let available: Bool?
    let error: String?
    let interval: Int?
    let totals: TrafficTotals?
    let processes: [TrafficProcess]?
    let processesExternal: [TrafficProcess]?
    let destinations: [TrafficDestination]?
    let newDestinations: [NewDestination]?
    let seenCount: Int?
    let countriesCount: Int?
    let series: TrafficSeries?
    let seconds: Int?
}

struct TrafficTotals: Decodable {
    let inRate: Double?
    let outRate: Double?
    let inBytes: Double?
    let outBytes: Double?
    let externalInRate: Double?
    let externalOutRate: Double?
    let externalInBytes: Double?
    let externalOutBytes: Double?
    let sockets: Int?
    let externalSockets: Int?
    let processes: Int?
    let destinations: Int?
    let internet: Int?
    let uncommon: Int?
}

struct TrafficProcess: Decodable, Identifiable {
    let pid: Int
    let name: String?
    let bytesIn: Double?
    let bytesOut: Double?
    let inRate: Double?
    let outRate: Double?

    var id: Int { pid }
}

struct TrafficDestination: Decodable, Identifiable {
    let host: String
    let port: Int?
    let service: String?
    let scope: String?
    let bytesIn: Double?
    let bytesOut: Double?
    let inRate: Double?
    let outRate: Double?
    let connections: Int?
    let processes: [String]?
    let firstSeen: Double?
    let uncommonPort: Bool?
    let net: NetOwner?
    let newCountry: Bool?
    let countryFirstSeen: Double?
    let firstSeenIso: String?

    var id: String { "\(host):\(port ?? 0)" }
}

struct NetOwner: Decodable {
    let status: String?
    let asn: Int?
    let prefix: String?
    let country: String?
    let countryName: String?
    let org: String?
    let orgRaw: String?
    let registry: String?
    let ptr: String?
}

struct NewDestination: Decodable, Identifiable {
    let key: String
    let host: String?
    let port: Int?
    let service: String?
    let scope: String?
    let firstSeen: Double?
    let lastSeen: Double?
    let bytesOut: Double?
    let bytesIn: Double?
    let process: String?
    let uncommonPort: Bool?
    let net: NetOwner?
    let newCountry: Bool?
    let countryFirstSeen: Double?
    let firstSeenIso: String?

    var id: String { key }
}

struct TrafficSeries: Decodable {
    let ts: [Double]?
    let inRate: [Double?]?
    let outRate: [Double?]?
}
