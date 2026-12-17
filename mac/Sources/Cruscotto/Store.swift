import Foundation
import Observation

/// Shared state and polling loops, ported from web/js/store.js.
/// Cadences: now 5 s, history 10 s, slow (services) 8 s.
@MainActor
@Observable
final class Store {
    static let serverKey = "serverURL"
    static let defaultServer = "http://127.0.0.1:8766"

    var info: Info?
    var now: NowResponse?
    var history: HistorySeries?
    var oldestTs: Double?
    var services: ServicesResponse?

    var range: Int = 1800
    var selectedView: AppView = .overview
    var copilotOpen = false

    var connected = false
    var loading = true
    var failures = 0
    var errorText: String?
    var historyError: String?
    var servicesError: String?
    var latencyMs: Int?
    var lastUpdate: Date?
    var serverURLString: String

    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored private var api: APIClient
    @ObservationIgnored private var started = false
    @ObservationIgnored private var nowTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var slowTask: Task<Void, Never>?
    @ObservationIgnored private var historyGeneration = 0

    init(overrideURL: String? = nil) {
        let initial = overrideURL
            ?? UserDefaults.standard.string(forKey: Self.serverKey)
            ?? Self.defaultServer
        serverURLString = initial
        api = APIClient(baseURL: URL(string: initial) ?? URL(string: Self.defaultServer)!)
    }

    // MARK: - Derived

    var sample: Sample? { now?.sample }

    var health: Health {
        Health.compute(sample: sample, info: info, errors: now?.errors ?? [:])
    }

    var uptimeSeconds: Double? { sample?.uptimeS }

    /// History trimmed to the selected window, exactly like sliceSeries().
    var historyForRange: HistorySeries? {
        history?.sliced(to: Double(range))
    }

    /// End of the selected window, anchored to the newest sample the server has.
    var windowEnd: Date {
        if let ts = sample?.ts {
            return Date(timeIntervalSince1970: ts / 1000)
        }
        if let time = now?.serverTime {
            return Date(timeIntervalSince1970: time / 1000)
        }
        return Date()
    }

    /// The x axis always spans the selected range, even when the archive is
    /// shorter: a 24-hour view stays a 24-hour view.
    var windowDomain: ClosedRange<Date> {
        let end = windowEnd
        return end.addingTimeInterval(-Double(range))...end
    }

    /// Seconds of history actually available, from the server's oldest row.
    var historyCoverage: TimeInterval? {
        guard let oldestTs else { return nil }
        return max(0, (windowEnd.timeIntervalSince1970 * 1000 - oldestTs) / 1000)
    }

    var historySince: Date? { Fmt.date(oldestTs) }

    var isWindowLimited: Bool {
        guard let coverage = historyCoverage else { return false }
        return coverage + 120 < Double(range)
    }

    var subtleTitle: String {
        info?.displayName ?? "Mac"
    }

    var connectionText: String {
        if let latencyMs { return "\(latencyMs) ms" }
        return connected ? "online" : "offline"
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        restartLoops()
    }

    func stop() {
        started = false
        nowTask?.cancel()
        historyTask?.cancel()
        slowTask?.cancel()
        nowTask = nil
        historyTask = nil
        slowTask = nil
    }

    func refresh() {
        Task { [weak self] in
            guard let self else { return }
            await self.pollNow()
            await self.pollHistory()
            await self.pollSlow()
        }
    }

    func setRange(_ seconds: Int) {
        guard range != seconds else { return }
        range = seconds
        historyGeneration += 1
        Task { [weak self] in await self?.pollHistory() }
        onUpdate?()
    }

    @discardableResult
    func setBaseURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return false }
        serverURLString = trimmed
        UserDefaults.standard.set(trimmed, forKey: Self.serverKey)
        api = APIClient(baseURL: url)
        resetState()
        if started { restartLoops() } else { start() }
        return true
    }

    private func resetState() {
        info = nil
        now = nil
        history = nil
        oldestTs = nil
        services = nil
        failures = 0
        connected = false
        loading = true
        errorText = nil
        historyError = nil
        servicesError = nil
        latencyMs = nil
        lastUpdate = nil
        historyGeneration += 1
    }

    // MARK: - Polling

    private func restartLoops() {
        nowTask?.cancel()
        historyTask?.cancel()
        slowTask?.cancel()

        nowTask = Task { [weak self] in
            guard let self else { return }
            await self.pollNow()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
                await self.pollNow()
            }
        }
        historyTask = Task { [weak self] in
            guard let self else { return }
            await self.pollHistory()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { break }
                await self.pollHistory()
            }
        }
        slowTask = Task { [weak self] in
            guard let self else { return }
            await self.pollSlow()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { break }
                await self.pollSlow()
            }
        }
    }

    private func pollNow() async {
        if info == nil {
            await fetchInfo()
        }
        let started = Date()
        do {
            let response: NowResponse = try await api.get("api/now", timeout: 15)
            guard response.sample != nil else {
                throw APIError.decoding("the snapshot has no sample")
            }
            now = response
            failures = 0
            connected = true
            loading = false
            errorText = nil
            latencyMs = Int(max(0, Date().timeIntervalSince(started)) * 1000)
            lastUpdate = Fmt.date(response.sample?.ts)
        } catch {
            failures += 1
            loading = false
            if failures >= 2 {
                connected = false
                errorText = "The server is not responding (\(error.localizedDescription)). Retrying every 5 seconds…"
            }
        }
        onUpdate?()
    }

    private func fetchInfo() async {
        do {
            let fetched: Info = try await api.get("api/info", timeout: 10)
            info = fetched
        } catch {
            // The now loop keeps retrying; a missing info block must not stop it.
        }
    }

    private func pollHistory() async {
        let generation = historyGeneration
        let seconds = TimeRange.historySeconds(for: range)
        do {
            let response: HistoryResponse = try await api.get(
                "api/history",
                query: ["seconds": String(seconds)],
                timeout: 20
            )
            guard generation == historyGeneration else { return }
            history = response.series
            oldestTs = response.oldestTs
            historyError = nil
        } catch {
            guard generation == historyGeneration else { return }
            historyError = error.localizedDescription
        }
        onUpdate?()
    }

    private func pollSlow() async {
        do {
            let fetched: ServicesResponse = try await api.get("api/services", timeout: 15)
            services = fetched
            servicesError = nil
        } catch {
            servicesError = error.localizedDescription
        }
        onUpdate?()
    }

    // MARK: - On-demand requests

    func fetchProcesses(query: String, category: String, sort: String, order: String) async throws -> ProcessesResponse {
        var params: [String: String] = [
            "limit": "1000",
            "sort": sort,
            "order": order,
        ]
        if !query.isEmpty { params["q"] = query }
        if !category.isEmpty { params["category"] = category }
        return try await api.get("api/processes", query: params, timeout: 15)
    }

    func fetchProcessDetail(pid: Int) async throws -> ProcessDetail {
        try await api.get("api/process/\(pid)", timeout: 12)
    }

    /// Used by Settings to validate an address before saving it.
    func probe(_ address: String) async -> Result<String, Error> {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.host != nil else {
            return .failure(APIError.invalidURL(address))
        }
        let client = APIClient(baseURL: url)
        let started = Date()
        do {
            let info: Info = try await client.get("api/info", timeout: 8)
            let latency = Int(max(0, Date().timeIntervalSince(started)) * 1000)
            let name = info.hostname?.replacingOccurrences(of: ".local", with: "") ?? "server"
            let model = info.model ?? "unknown model"
            return .success("\(name) · \(model) · \(latency) ms")
        } catch {
            return .failure(error)
        }
    }
}
