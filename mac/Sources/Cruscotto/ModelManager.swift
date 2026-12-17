import SwiftUI

// MARK: - Memory impact estimate

enum MemoryImpact {
    case low, moderate, high, insufficient, unknown

    var label: String {
        switch self {
        case .low: return "Low impact"
        case .moderate: return "Moderate impact"
        case .high: return "High impact"
        case .insufficient: return "Insufficient resources"
        case .unknown: return "No estimate"
        }
    }

    var tone: Tone {
        switch self {
        case .low: return .ok
        case .moderate: return .warn
        case .high: return .crit
        case .insufficient: return .crit
        case .unknown: return .muted
        }
    }

    var detail: String {
        switch self {
        case .low:
            return "Enough memory is available for the estimated workload."
        case .moderate:
            return "Loading is possible, but the remaining memory headroom will be reduced."
        case .high:
            return "Loading may cause memory pressure or swapping. Close other heavy apps if you can."
        case .insufficient:
            return "The estimated requirement exceeds currently available memory. The backend may refuse to load; you can still try, nothing is blocked here."
        case .unknown:
            return "This runtime does not publish a memory estimate. Loading is managed by the runtime itself."
        }
    }
}

struct MemoryEstimate {
    let total: Double?
    let used: Double?
    let available: Double?
    let requirement: Double?
    let additional: Double
    let headroom: Double?
    let impact: MemoryImpact

    static func make(memory: CatalogMemory?, model: CatalogModel?) -> MemoryEstimate {
        let total = memory?.physicalRamBytes
        let used = memory?.currentUsedBytes
        let available = memory?.availableBytes ?? {
            guard let total, let used else { return nil }
            return max(total - used, 0)
        }()
        let requirement = model?.estimatedRamBytes
        let loaded = model?.loaded == true
        let additional = loaded ? 0 : (requirement ?? 0)
        var headroom: Double?
        if let available, requirement != nil || loaded {
            headroom = available - additional
        }
        let impact: MemoryImpact
        if loaded {
            impact = .low
        } else if requirement == nil {
            impact = .unknown
        } else if let headroom, let total, total > 0 {
            if headroom < 0 {
                impact = .insufficient
            } else if headroom < total * 0.10 {
                impact = .high
            } else if headroom < total * 0.25 {
                impact = .moderate
            } else {
                impact = .low
            }
        } else {
            impact = .unknown
        }
        return MemoryEstimate(
            total: total,
            used: used,
            available: available,
            requirement: requirement,
            additional: additional,
            headroom: headroom,
            impact: impact
        )
    }
}

// MARK: - Model manager model

@MainActor
final class ModelManagerModel: ObservableObject {
    @Published var catalog: ModelCatalogResponse?
    @Published var error: String?
    @Published var selectedProviderID: String
    @Published var selectedModelID: String?
    @Published var loadingAction: String?
    @Published var actionError: String?

    private var client: APIClient?
    private var task: Task<Void, Never>?
    private var serverURL: String?

    init(providerID: String, modelID: String) {
        selectedProviderID = providerID
        selectedModelID = modelID.isEmpty ? nil : modelID
    }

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
            while !Task.isCancelled {
                await self?.load(client: client)
                let delay: UInt64 = (self?.loadingAction != nil) ? 1_500_000_000 : 4_000_000_000
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func refresh() {
        guard let client else { return }
        Task { [weak self] in
            await self?.load(client: client)
        }
    }

    private func load(client: APIClient) async {
        do {
            let fetched: ModelCatalogResponse = try await client.get("api/ai/playground/models", timeout: 25)
            catalog = fetched
            error = nil
            reconcileSelection()
        } catch {
            self.error = error.localizedDescription
        }
    }

    var selectedProvider: CatalogProvider? {
        catalog?.providers.first { $0.id == selectedProviderID } ?? catalog?.providers.first
    }

    var selectedModel: CatalogModel? {
        selectedProvider?.modelDetails?.first { $0.id == selectedModelID }
    }

    private func reconcileSelection() {
        guard let catalog, !catalog.providers.isEmpty else { return }
        if !catalog.providers.contains(where: { $0.id == selectedProviderID }) {
            selectedProviderID = catalog.providers[0].id
            selectedModelID = nil
        }
        guard let provider = catalog.providers.first(where: { $0.id == selectedProviderID }) else { return }
        let details = provider.modelDetails ?? []
        if let current = selectedModelID, details.contains(where: { $0.id == current }) { return }
        if let preferred = provider.defaultModel, details.contains(where: { $0.id == preferred }) {
            selectedModelID = preferred
        } else {
            selectedModelID = details.first?.id
        }
    }

    func select(providerID: String, modelID: String) {
        selectedProviderID = providerID
        selectedModelID = modelID
        actionError = nil
    }

    func loadSelected() {
        guard let model = selectedModel, let provider = selectedProvider else { return }
        run(action: "load", provider: provider.id, model: model.id, timeout: 900)
    }

    func unloadSelected() {
        guard let model = selectedModel, let provider = selectedProvider else { return }
        run(action: "unload", provider: provider.id, model: model.id, timeout: 180)
    }

    private func run(action: String, provider: String, model: String, timeout: TimeInterval) {
        guard let client else { return }
        loadingAction = action
        actionError = nil
        let path = action == "load" ? "api/ai/models/load" : "api/ai/models/unload"
        let body = ModelActionRequest(provider: provider, model: model)
        Task { [weak self] in
            do {
                let _: ModelActionResponse = try await client.post(path, body: body, timeout: timeout)
                self?.loadingAction = nil
                self?.refresh()
            } catch {
                self?.loadingAction = nil
                self?.actionError = error.localizedDescription
                self?.refresh()
            }
        }
    }
}

private struct ModelActionRequest: Encodable {
    let provider: String
    let model: String
}

private struct ModelActionResponse: Decodable {
    let ok: Bool?
    let model: String?
    let result: ModelActionResult?
}

private struct ModelActionResult: Decodable {
    let status: String?
    let message: String?
}

// MARK: - Model manager view

struct ModelManagerView: View {
    let store: Store
    let initialProviderID: String
    let initialModelID: String
    let onUse: (String, String) -> Void
    let onClose: () -> Void

    @StateObject private var manager: ModelManagerModel

    init(store: Store,
         initialProviderID: String,
         initialModelID: String,
         onUse: @escaping (String, String) -> Void,
         onClose: @escaping () -> Void) {
        self.store = store
        self.initialProviderID = initialProviderID
        self.initialModelID = initialModelID
        self.onUse = onUse
        self.onClose = onClose
        _manager = StateObject(wrappedValue: ModelManagerModel(providerID: initialProviderID, modelID: initialModelID))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            if let catalog = manager.catalog {
                HStack(alignment: .top, spacing: 0) {
                    modelList(catalog)
                        .frame(width: 350)
                    Rectangle().fill(Theme.borderSoft).frame(width: 1)
                    detail(catalog, memory: catalog.memory)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else if let error = manager.error {
                ErrorNote(title: "Cannot read models", message: error)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading providers and models…")
                        .font(Theme.sans(11.5))
                        .foregroundStyle(Theme.muted)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 900, height: 650)
        .background(Theme.bg)
        .onAppear { manager.start(serverURL: store.serverURLString) }
        .onDisappear { manager.stop() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Models")
                    .font(Theme.sans(14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Select a model, check its memory impact, then load it or use it in the Playground.")
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            if let memory = manager.catalog?.memory, let total = memory.physicalRamBytes {
                let used = memory.currentUsedBytes
                Text("RAM \(Fmt.bytes(used)) / \(Fmt.bytes(total))")
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.muted)
            }
            Button {
                manager.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh providers and model status")
            Button("Done") { onClose() }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .background(.bar)
    }

    // MARK: List

    private func modelList(_ catalog: ModelCatalogResponse) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(catalog.providers) { provider in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(provider.available == true ? Theme.success : Theme.critical)
                                .frame(width: 6, height: 6)
                            Text(provider.name)
                                .font(Theme.sans(11.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text(provider.runtime ?? provider.kind ?? "")
                                .font(Theme.sans(9.5))
                                .foregroundStyle(Theme.muted2)
                                .lineLimit(1)
                            Spacer()
                            if provider.local == true {
                                Chip(text: "local", tone: .neutral)
                            } else if provider.id == "openai" {
                                Chip(text: "remote", tone: .warn)
                            }
                        }
                        if provider.available != true, let providerError = provider.error, !providerError.isEmpty {
                            Text(providerError)
                                .font(Theme.sans(9.5))
                                .foregroundStyle(Theme.muted2)
                                .lineLimit(2)
                        }
                        let details = provider.modelDetails ?? []
                        if details.isEmpty {
                            EmptyNote(text: "No models reported.")
                        } else {
                            VStack(spacing: 4) {
                                ForEach(details) { model in
                                    modelRow(provider: provider, model: model)
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func modelRow(provider: CatalogProvider, model: CatalogModel) -> some View {
        let selected = manager.selectedProviderID == provider.id && manager.selectedModelID == model.id
        return Button {
            manager.select(providerID: provider.id, modelID: model.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.id)
                        .font(Theme.code(11, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    modelStateChip(model)
                }
                HStack(spacing: 5) {
                    if let quant = model.quantization {
                        Chip(text: quant, tone: .neutral)
                    }
                    if let disk = model.sizeOnDiskBytes {
                        Text(Fmt.bytes(disk))
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                    if let context = model.contextLength, context > 0 {
                        Text("\(Int(context / 1024))K ctx")
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.muted2)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.primary.opacity(0.12) : Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Theme.primary : Theme.borderSoft, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func modelStateChip(_ model: CatalogModel) -> some View {
        if model.isLoading == true {
            Chip(text: "loading", tone: .warn)
        } else if model.loaded == true {
            Chip(text: "loaded", tone: .ok)
        } else {
            Chip(text: "not loaded", tone: .muted)
        }
    }

    // MARK: Detail

    @ViewBuilder
    private func detail(_ catalog: ModelCatalogResponse, memory: CatalogMemory?) -> some View {
        if let model = manager.selectedModel, let provider = manager.selectedProvider {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(model.id)
                                    .font(Theme.code(15, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .textSelection(.enabled)
                                modelStateChip(model)
                            }
                            Text([provider.name, provider.runtime ?? provider.kind, provider.baseUrl]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(Theme.sans(10.5))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        HStack(spacing: 6) {
                            if let display = model.displayName, display != model.id {
                                Chip(text: display, tone: .muted)
                            }
                            if let quant = model.quantization { Chip(text: quant, tone: .neutral) }
                            if let engine = model.engineType { Chip(text: engine, tone: .neutral) }
                            if let context = model.contextLength, context > 0 {
                                Chip(text: "\(Int(context / 1024))K context", tone: .neutral)
                            }
                            if model.pinned == true { Chip(text: "pinned", tone: .neutral) }
                        }

                        let estimate = MemoryEstimate.make(memory: memory, model: model)
                        memoryPanel(estimate, model: model)
                        detailsPanel(model: model, provider: provider, memory: memory)

                        Text("Estimates come from oMLX's model metadata and the machine's live memory reading. They are guidance, not a guarantee; only the runtime decides whether a model fits.")
                            .font(Theme.sans(9.5))
                            .foregroundStyle(Theme.muted2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                }
                Rectangle().fill(Theme.borderSoft).frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    if let actionError = manager.actionError, !actionError.isEmpty {
                        ErrorNote(title: "Action failed", message: actionError)
                    }
                    if let loading = manager.loadingAction {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(loading == "load"
                                 ? "Loading \(model.id) into memory… this can take a while."
                                 : "Unloading \(model.id)…")
                                .font(Theme.sans(10.5))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    actions(model: model, provider: provider)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.bar)
            }
        } else {
            EmptyNote(text: "Select a model on the left to see its memory impact.")
                .padding(20)
        }
    }

    private func memoryPanel(_ estimate: MemoryEstimate, model: CatalogModel) -> some View {
        Panel("Memory impact", subtitle: "Before loading \(model.id)") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if model.loaded == true {
                        Chip(text: "Already loaded", tone: .ok)
                        Text("Its requirement is already part of current memory usage; unloading it frees that memory.")
                            .font(Theme.sans(10.5))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Chip(text: estimate.impact.label, tone: estimate.impact.tone)
                        Text(estimate.impact.detail)
                            .font(Theme.sans(10.5))
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                MemorySegmentedBar(estimate: estimate, tone: estimate.impact.tone)

                HStack(spacing: 14) {
                    legendDot(color: Theme.primary.opacity(0.55), label: "Used")
                    legendDot(color: estimate.impact.tone == .muted ? Theme.muted2 : estimate.impact.tone.color, label: model.loaded == true ? "Model (already used)" : "Estimated model")
                    legendDot(color: Theme.track, label: "Remaining", bordered: true)
                }

                KeyValueGrid(rows: memoryRows(estimate, model: model))
            }
        }
    }

    private func memoryRows(_ estimate: MemoryEstimate, model: CatalogModel) -> [(String, String)] {
        var rows: [(String, String)] = []
        rows.append(("Physical RAM", Fmt.bytes(estimate.total)))
        if let used = estimate.used, let total = estimate.total, total > 0 {
            rows.append(("Current memory usage", "\(Fmt.bytes(used)) (\(String(format: "%.0f%%", used / total * 100)))"))
        } else {
            rows.append(("Current memory usage", Fmt.bytes(estimate.used)))
        }
        rows.append(("Available memory", Fmt.bytes(estimate.available)))
        rows.append(("Model size on disk", model.sizeOnDiskBytes.map { Fmt.bytes($0) } ?? "—"))
        rows.append(("Estimated RAM requirement", model.estimatedRamBytes.map { Fmt.bytes($0) } ?? "—"))
        if model.loaded == true {
            rows.append(("Remaining headroom", estimate.headroom.map { Fmt.bytes(max($0, 0)) } ?? "—"))
        } else {
            rows.append(("Expected remaining headroom", estimate.headroom.map { Fmt.bytes($0) } ?? "—"))
        }
        if let actual = model.actualRamBytes {
            rows.append(("Resident size (reported)", Fmt.bytes(actual)))
        }
        return rows
    }

    private func legendDot(color: Color, label: String, bordered: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 9, height: 9)
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(bordered ? Theme.border : Color.clear, lineWidth: 1)
                )
            Text(label)
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted2)
        }
    }

    private func detailsPanel(model: CatalogModel, provider: CatalogProvider, memory: CatalogMemory?) -> some View {
        Panel("Model", subtitle: "What the runtime reports for this model") {
            KeyValueGrid(rows: [
                ("Provider", provider.name),
                ("Runtime", provider.runtime ?? provider.kind ?? "—"),
                ("Engine", model.engineType ?? "—"),
                ("Type", model.modelType ?? "—"),
                ("Quantization", model.quantization ?? "—"),
                ("Context length", model.contextLength.map { "\(Int($0)) tokens" } ?? "—"),
                ("Manual load/unload", provider.canLoad == true ? "Supported (oMLX)" : "Managed by the runtime process"),
                ("Loaded models", (memory?.loadedModels ?? []).isEmpty ? "None" : (memory?.loadedModels ?? []).joined(separator: ", ")),
            ])
        }
    }

    private func actions(model: CatalogModel, provider: CatalogProvider) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if provider.canLoad != true {
                Text("\(provider.name) has no load/unload API in this app: the models are served by its own process and cannot be loaded or evicted from here.")
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.muted2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.loaded != true && model.isLoading != true {
                Text("oMLX can load this model now. Loading is never blocked here, but the backend may refuse it if memory is insufficient (HTTP 507) or another load is in progress (HTTP 409).")
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.muted2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if provider.canLoad == true {
                    if model.loaded == true {
                        Button {
                            manager.unloadSelected()
                        } label: {
                            Label("Unload model", systemImage: "eject")
                                .font(Theme.sans(11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(manager.loadingAction != nil || model.isLoading == true)
                    } else {
                        Button {
                            manager.loadSelected()
                        } label: {
                            Label("Load model", systemImage: "arrow.down.circle")
                                .font(Theme.sans(11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .disabled(manager.loadingAction != nil || model.isLoading == true || provider.available != true)
                    }
                }
                Spacer()
                Button {
                    onUse(provider.id, model.id)
                } label: {
                    Label("Use in Playground", systemImage: "bubble.left.and.bubble.right")
                        .font(Theme.sans(11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(provider.available != true)
            }
        }
    }
}

struct MemorySegmentedBar: View {
    let estimate: MemoryEstimate
    let tone: Tone

    var body: some View {
        GeometryReader { geometry in
            let total = estimate.total ?? 0
            let usedFraction = total > 0 ? min(max((estimate.used ?? 0) / total, 0), 1) : 0
            let addFraction = total > 0 ? min(max(estimate.additional / total, 0), max(1 - usedFraction, 0)) : 0
            let usedWidth = geometry.size.width * usedFraction
            let addWidth = geometry.size.width * addFraction
            let addColor = tone == .muted ? Theme.muted2 : tone.color
            HStack(spacing: 0) {
                Rectangle().fill(Theme.primary.opacity(0.55)).frame(width: usedWidth)
                Rectangle().fill(addColor).frame(width: addWidth)
                Rectangle().fill(Theme.track)
            }
        }
        .frame(height: 12)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }
}
