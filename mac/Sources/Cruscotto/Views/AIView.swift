import SwiftUI
import Combine

@MainActor
final class AIViewModel: ObservableObject {
    @Published var status: AIStatusResponse?
    @Published var models: [AIModel] = []
    @Published var usage: AIUsageResponse?
    @Published var error: String?
    @Published var modelsError: String?
    @Published var usageError: String?

    private var client: APIClient?
    private var task: Task<Void, Never>?
    private var serverURL: String?

    func start(serverURL: String) {
        if self.serverURL == serverURL, task != nil { return }
        stop()
        self.serverURL = serverURL
        guard let base = URL(string: serverURL) else {
            error = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        self.client = client
        task = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                await self?.load(client: client, includeSlow: tick % 3 == 0)
                tick += 1
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func load(client: APIClient, includeSlow: Bool) async {
        do {
            let fetched: AIStatusResponse = try await client.get("api/ai/status", timeout: 15)
            status = fetched
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        guard includeSlow else { return }
        do {
            let fetched: AIModelsResponse = try await client.get("api/ai/models", timeout: 20)
            models = fetched.models.filter { $0.isHidden != true }
            modelsError = nil
        } catch {
            modelsError = error.localizedDescription
        }
        do {
            let fetched: AIUsageResponse = try await client.get(
                "api/ai/usage", query: ["range": "today"], timeout: 20
            )
            usage = fetched
            usageError = nil
        } catch {
            usageError = error.localizedDescription
        }
    }
}

struct AIView: View {
    let store: Store
    @StateObject private var model = AIViewModel()

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 40)
        }
        .onAppear { model.start(serverURL: store.serverURLString) }
        .onDisappear { model.stop() }
        .onChange(of: store.serverURLString) { _, value in model.start(serverURL: value) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = model.status {
                if let providers = status.providers, !providers.isEmpty {
                    providersPanel(providers)
                }
                if status.available {
                    if status.providers != nil {
                        SectionLabel(text: "oMLX")
                    }
                    statStrip(status)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 12) {
                            modelPanel(status)
                            modelsPanel
                        }
                        VStack(spacing: 12) {
                            serverPanel(status)
                            usagePanel
                        }
                    }
                } else {
                    modelsPanel
                }
                memoryPanel
            } else if let error = model.error {
                ErrorNote(title: "Inference server unavailable", message: error)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the inference server…")
                        .font(Theme.sans(11.5))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.top, 8)
            }
        }
    }

    private func providersPanel(_ providers: [AIProvider]) -> some View {
        Panel("Inference providers", subtitle: "Local inference servers discovered on this machine") {
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ], spacing: 12) {
                ForEach(providers) { provider in
                    ProviderCard(provider: provider)
                }
            }
        }
    }

    private func statStrip(_ status: AIStatusResponse) -> some View {
        let totals = status.totals
        let memory = status.memory
        let memoryValue = Fmt.bytes(memory?.usedBytes)
        let memorySub = memory?.maxBytes.map { "of \(Fmt.bytes($0)) ceiling" } ?? "memory ceiling unknown"
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            StatCell(label: "Active model",
                     value: status.available ? (status.activeModel ?? "None") : "Unavailable",
                     sub: Text(status.available ? "resident in oMLX" : (status.error ?? "server unavailable")))
            StatCell(label: "Model memory", value: memoryValue, sub: Text(memorySub))
            StatCell(label: "Generation speed",
                     value: totals?.avgGenerationTps.map { "\(Fmt.number($0, digits: 1)) tok/s" } ?? "—",
                     sub: Text(totals?.avgPrefillTps.map { "\(Fmt.number($0, digits: 0)) tok/s prefill" } ?? "not measured"))
            StatCell(label: "Prompt cache",
                     value: totals?.cacheEfficiency.map { Fmt.pct($0) } ?? "—",
                     sub: Text(totals?.cachedTokens.map { "\(Fmt.integer(Double($0) / 1_000_000))M cached tokens" } ?? "no cache data"))
            StatCell(label: "Requests served",
                     value: totals?.requests.map(String.init) ?? "—",
                     sub: Text("\(totals?.activeRequests ?? 0) active · \(totals?.waitingRequests ?? 0) waiting"))
        }
    }

    private func modelPanel(_ status: AIStatusResponse) -> some View {
        let activity = status.modelActivity?.first { $0.id == status.activeModel }
            ?? status.modelActivity?.first
        let memory = status.memory
        let used = memory?.usedBytes ?? activity?.actualSize
        let max = memory?.maxBytes
        return Panel("Loaded model", subtitle: "What the inference server holds in memory") {
            if let activity {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(activity.id)
                            .font(Theme.mono(13, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        if activity.pinned == true {
                            Chip(text: "pinned", tone: .neutral)
                        }
                        if activity.isLoading == true {
                            Chip(text: "loading", tone: .warn)
                        } else {
                            Chip(text: "resident", tone: .ok)
                        }
                    }
                    if let pressure = memory?.pressureLevel {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(pressureTone(pressure).color)
                                .frame(width: 5, height: 5)
                            Text("memory pressure \(pressure)")
                                .font(Theme.mono(9))
                                .foregroundStyle(Theme.muted2)
                        }
                    }
                    if let used, let max, max > 0 {
                        GaugeBar(fraction: used / max, tone: used / max > 0.9 ? .crit : used / max > 0.75 ? .warn : .ok)
                        Text("\(Fmt.bytes(used)) of \(Fmt.bytes(max))")
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.muted2)
                    }
                    KeyValueGrid(rows: [
                        ("Actual size", Fmt.bytes(activity.actualSize)),
                        ("Estimated size", Fmt.bytes(activity.estimatedSize)),
                        ("Idle", Fmt.uptime(activity.idleSeconds)),
                        ("Requests", "\(activity.activeRequests ?? 0) active · \(activity.waitingRequests ?? 0) waiting"),
                        ("Load state", activity.isLoading == true
                            ? "loading for \(Fmt.integer(activity.loadingElapsedSeconds)) s"
                            : "ready"),
                    ])
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    EmptyNote(text: "No model is resident right now. oMLX loads one on the next request.")
                    KeyValueGrid(rows: [
                        ("Default model", status.defaultModel ?? "—"),
                        ("Memory ceiling", Fmt.bytes(memory?.maxBytes)),
                    ])
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func serverPanel(_ status: AIStatusResponse) -> some View {
        let server = status.server
        let totals = status.totals
        let kernels = (server?.customKernels ?? [:]).sorted { $0.key < $1.key }
        return Panel("Inference server", subtitle: "oMLX / Splash, read-only details") {
            VStack(alignment: .leading, spacing: 10) {
                KeyValueGrid(rows: [
                    ("Endpoint", status.baseUrl ?? "—"),
                    ("Version", status.version ?? server?.version ?? "—"),
                    ("Uptime", Fmt.uptime(status.uptimeS ?? server?.uptimeSeconds)),
                    ("Default model", status.defaultModel ?? server?.defaultModel ?? "—"),
                    ("Models", server?.modelsDiscovered.map { "\($0) discovered · \(server?.modelsLoaded ?? 0) loaded" } ?? "—"),
                    ("Requests", "\(totals?.requests ?? server?.totalRequests ?? 0) served · \(totals?.activeRequests ?? server?.activeRequests ?? 0) active"),
                    ("Prompt tokens", Fmt.integer((totals?.promptTokens ?? server?.totalPromptTokens).map(Double.init))),
                    ("Completion tokens", Fmt.integer((totals?.completionTokens ?? server?.totalCompletionTokens).map(Double.init))),
                    ("Cache efficiency", (totals?.cacheEfficiency ?? server?.cacheEfficiency).map { Fmt.pct($0) } ?? "—"),
                    ("Prefill", (totals?.avgPrefillTps ?? server?.avgPrefillTps).map { "\(Fmt.number($0, digits: 0)) tok/s" } ?? "—"),
                    ("Generation", (totals?.avgGenerationTps ?? server?.avgGenerationTps).map { "\(Fmt.number($0, digits: 1)) tok/s" } ?? "—"),
                ])
                if !kernels.isEmpty {
                    HStack(spacing: 5) {
                        SectionLabel(text: "Custom kernels")
                        Spacer()
                        ForEach(kernels, id: \.key) { kernel in
                            Chip(text: kernel.key,
                                 tone: kernel.value.available == true ? .ok : .crit)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var modelsPanel: some View {
        Panel("Models available", subtitle: "oMLX registry and OpenAI-compatible /v1/models") {
            if let error = model.modelsError {
                ErrorNote(title: "Cannot list models", message: error)
            } else if model.models.isEmpty {
                EmptyNote(text: "No models reported by any provider.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(sortedModels) { entry in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.id)
                                        .font(Theme.mono(10.5))
                                        .foregroundStyle(Theme.text2)
                                        .lineLimit(1)
                                    Text(entry.provider ?? "oMLX")
                                        .font(Theme.sans(9.5))
                                        .foregroundStyle(Theme.muted2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help("\(entry.provider ?? "oMLX") · \(entry.id)")
                                Chip(text: entry.modelType ?? entry.engineType ?? "—")
                                Text(entry.contextLength.map { "\(Int($0 / 1024))K" } ?? "—")
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: 48, alignment: .trailing)
                                Text(sizeText(entry))
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: 68, alignment: .trailing)
                                stateChip(entry)
                                    .frame(width: 58, alignment: .trailing)
                            }
                            .padding(.vertical, 4)
                            Divider().overlay(Theme.borderSoft)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var usagePanel: some View {
        let totals = model.usage?.totals
        return Panel("Usage today", subtitle: "oMLX request and token counters for today") {
            if let error = model.usageError {
                ErrorNote(title: "Usage unavailable", message: error)
            } else if let totals {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        usageStat("Requests", totals.requests.map(String.init) ?? "—")
                        usageStat("Tokens", totals.totalTokens.map { Fmt.integer(Double($0) / 1_000) + "K" } ?? "—")
                        usageStat("Cache", totals.cacheEfficiency.map { Fmt.pct($0 * 100) } ?? "—")
                        usageStat("Gen", totals.generationTps.map { Fmt.number($0, digits: 1) } ?? "—")
                    }
                    Divider().overlay(Theme.borderSoft)
                    if let entries = model.usage?.models, !entries.isEmpty {
                        ForEach(entries) { entry in
                            HStack(spacing: 8) {
                                Text(entry.modelId)
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.text2)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(entry.requests.map(String.init) ?? "—")
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: 44, alignment: .trailing)
                                Text(entry.totalTokens.map { Fmt.integer(Double($0) / 1_000) + "K" } ?? "—")
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: 48, alignment: .trailing)
                                Text(entry.generationTps.map { Fmt.number($0, digits: 1) } ?? "—")
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        EmptyNote(text: "No requests recorded today.")
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading usage…").font(Theme.sans(10.5)).foregroundStyle(Theme.muted)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var memoryPanel: some View {
        let sample = store.sample
        let entries: [(String, Double?, Color)] = [
            ("AI model", sample?.memModel, Theme.pink),
            ("Coding agents", sample?.memAgents, Theme.primary),
            ("System", sample?.memSystem, Theme.warning),
            ("Apps", sample?.memApp, Theme.success),
            ("Other", sample?.memOther, Theme.gray),
            ("Unattributed", sample?.memUnattributed, Theme.gray2),
        ]
        let total = sample?.memTotal ?? entries.compactMap { $0.1 }.reduce(0, +)
        return Panel("Memory attribution", subtitle: "Footprint where available, resident memory otherwise") {
            VStack(spacing: 6) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 10) {
                        Text(entry.0)
                            .font(Theme.sans(10.5))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 110, alignment: .leading)
                        GaugeBar(fraction: total > 0 ? (entry.1 ?? 0) / total : 0, color: entry.2)
                            .frame(maxWidth: .infinity)
                        Text(Fmt.bytes(entry.1))
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.text2)
                            .frame(width: 76, alignment: .trailing)
                        Text(total > 0 ? Fmt.pct(((entry.1 ?? 0) / total) * 100) : "—")
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.muted2)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var sortedModels: [AIModel] {
        model.models.sorted { left, right in
            if (left.loaded == true) != (right.loaded == true) { return left.loaded == true }
            if (left.isDefault == true) != (right.isDefault == true) { return left.isDefault == true }
            return left.id.localizedCaseInsensitiveCompare(right.id) == .orderedAscending
        }
    }

    private func sizeText(_ entry: AIModel) -> String {
        if let formatted = entry.actualSizeFormatted, entry.actualSize ?? 0 > 0 { return formatted }
        if let formatted = entry.estimatedSizeFormatted { return formatted }
        return Fmt.bytes(entry.actualSize ?? entry.estimatedSize)
    }

    private func stateChip(_ entry: AIModel) -> some View {
        if entry.loaded == true { return Chip(text: "loaded", tone: .ok) }
        if entry.isLoading == true { return Chip(text: "loading", tone: .warn) }
        if entry.isDefault == true { return Chip(text: "default", tone: .neutral) }
        return Chip(text: "idle")
    }

    private func pressureTone(_ pressure: String) -> Tone {
        switch pressure {
        case "critical", "hard": return .crit
        case "warning", "soft": return .warn
        case "ok": return .ok
        default: return .muted
        }
    }

    private func usageStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.muted2)
            Text(value)
                .font(Theme.mono(14, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
    }
}

/// One local inference server: oMLX, MLX Metal or vLLM Metal.
private struct ProviderCard: View {
    let provider: AIProvider

    private var available: Bool { provider.available == true }

    private var modelText: String {
        guard let model = provider.activeModel, !model.isEmpty else {
            return "No model loaded"
        }
        if model.hasPrefix("/") {
            return URL(fileURLWithPath: model).lastPathComponent
        }
        return model
    }

    private var uptime: Double? {
        provider.uptimeS ?? provider.process?.uptimeS
    }

    private var memoryBytes: Double? {
        provider.process?.rssBytes ?? provider.memory?.usedBytes
    }

    private var memoryText: String {
        if provider.kind == "omlx",
           let used = provider.memory?.usedBytes,
           let max = provider.memory?.maxBytes, max > 0 {
            return "\(Fmt.bytes(used)) / \(Fmt.bytes(max))"
        }
        return Fmt.bytes(memoryBytes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(available ? Theme.success : Theme.critical)
                    .frame(width: 7, height: 7)
                Text(provider.name)
                    .font(Theme.sans(13, weight: .semibold))
                    .foregroundStyle(Theme.text)
                if let version = provider.version, !version.isEmpty {
                    Chip(text: version)
                }
                Spacer()
                if let instances = provider.instances, instances.count > 1 {
                    Chip(text: "\(instances.count) instances")
                        .help(instances.joined(separator: "\n"))
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "network")
                    .font(.system(size: 10))
                Text(provider.baseUrl ?? "—")
                    .font(Theme.code(10.5))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(Theme.muted)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Model")
                    .font(Theme.sans(10, weight: .medium))
                    .foregroundStyle(Theme.muted2)
                Text(modelText)
                    .font(Theme.code(11))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(provider.activeModel ?? "")
            }

            HStack(alignment: .top, spacing: 16) {
                metric("Uptime", Fmt.uptime(uptime))
                metric("Memory", memoryText)
                metric("CPU", Fmt.pct(provider.process?.cpuPct))
                if provider.kind == "omlx" {
                    metric("Requests", provider.totals?.requests.map(String.init) ?? "—")
                    metric("Generation", provider.totals?.avgGenerationTps.map {
                        "\(Fmt.number($0, digits: 1)) tok/s"
                    } ?? "—")
                } else {
                    metric("Models", String(provider.models?.count ?? 0))
                }
            }

            if let error = provider.error, !error.isEmpty {
                Text(error)
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.critical)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notes = provider.notes, !notes.isEmpty {
                Text(notes)
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.deep)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(available ? Theme.borderSoft : Theme.critical.opacity(0.3), lineWidth: 1)
        )
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.sans(9.5, weight: .medium))
                .foregroundStyle(Theme.muted2)
            Text(value)
                .font(Theme.mono(11, weight: .medium))
                .foregroundStyle(Theme.text2)
                .lineLimit(1)
        }
    }
}
