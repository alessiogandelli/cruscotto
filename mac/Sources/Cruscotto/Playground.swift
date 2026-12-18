import Foundation
import Combine

// MARK: - Rich model catalog (/api/ai/playground/models)

struct CatalogMemory: Decodable, Equatable {
    let physicalRamBytes: Double?
    let currentUsedBytes: Double?
    let availableBytes: Double?
    let swapUsedBytes: Double?
    let pressurePct: Double?
    let engineUsedBytes: Double?
    let engineCeilingBytes: Double?
    let activeModel: String?
    let loadedModels: [String]?
    let loadingModels: [String]?
}

struct CatalogModel: Decodable, Identifiable, Equatable {
    let id: String
    let displayName: String?
    let providerId: String?
    let provider: String?
    let runtime: String?
    let loaded: Bool?
    let isLoading: Bool?
    let isDefault: Bool?
    let isHelper: Bool?
    let engineType: String?
    let modelType: String?
    let contextLength: Double?
    let pinned: Bool?
    let quantization: String?
    let sizeOnDiskBytes: Double?
    let estimatedRamBytes: Double?
    let actualRamBytes: Double?
    let canLoad: Bool?
    let canUnload: Bool?
}

struct CatalogProvider: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String?
    let baseUrl: String?
    let available: Bool?
    let error: String?
    let models: [String]?
    let defaultModel: String?
    let local: Bool?
    let auth: String?
    let canLoad: Bool?
    let canUnload: Bool?
    let runtime: String?
    let modelDetails: [CatalogModel]?
}

struct ModelCatalogResponse: Decodable {
    let generatedAt: Double?
    let memory: CatalogMemory?
    let providers: [CatalogProvider]
}

// MARK: - Conversations

struct PlaygroundMessage: Identifiable, Equatable, Codable {
    var id: UUID = UUID()
    let role: String
    var content: String
    var reasoning: String = ""
    var failed: Bool = false
    var durationSeconds: Double? = nil
    var completionTokens: Int? = nil
    var tokensPerSecond: Double? = nil

    init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

struct PlaygroundConversation: Identifiable, Equatable, Codable {
    var id: UUID = UUID()
    var title: String = "New conversation"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var providerID: String = "omlx"
    var modelID: String = ""
    var messages: [PlaygroundMessage] = []
}

/// Plain chat workbench: provider + model picker, conversation history saved on
/// this Mac, optional advanced settings. Deliberately independent of
/// CopilotViewModel: it never attaches machine context or diagnostic modes.
@MainActor
final class PlaygroundModel: ObservableObject {
    @Published var providers: [CatalogProvider] = []
    @Published var providersError: String?
    @Published var selectedProviderID = "omlx"
    @Published var selectedModel = ""
    @Published var conversations: [PlaygroundConversation] = []
    @Published var activeConversationID: UUID?
    @Published var input = ""
    @Published var streaming = false
    @Published var error: String?
    @Published var systemPrompt = ""
    @Published var temperature = 0.7
    @Published var maxTokens = 1024
    @Published var thinking = false
    @Published var showSettings = false
    @Published var showModelManager = false
    @Published var showHistory = true
    @Published var renamingID: UUID?
    @Published var renameText = ""
    @Published var deletingID: UUID?
    @Published var streamStartedAt: Date?
    @Published var composerHeight: CGFloat = 46
    @Published var streamedChunks = 0
    /// One-shot composer option: asks the model for a self-contained HTML
    /// artifact. It is applied to the next send and then reset.
    @Published var artifactMode = false

    static let artifactInstruction = """
    Produce the answer as a single self-contained HTML document inside one ```html fenced code block. Put all CSS and JavaScript inline. Do not use external resources: no CDN scripts or stylesheets, no remote fonts or images (inline data: URIs are fine). The document must render and work offline in a sandboxed preview.
    """

    private var loadTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var serverURL: String?
    private var savedURL: URL?
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    init() {
        loadFromDisk()
        if conversations.isEmpty {
            let conversation = PlaygroundConversation(providerID: selectedProviderID, modelID: selectedModel)
            conversations = [conversation]
            activeConversationID = conversation.id
        } else if activeConversationID == nil || !conversations.contains(where: { $0.id == activeConversationID }) {
            activeConversationID = conversations.last?.id
        }
        if let active = activeConversation {
            selectedProviderID = active.providerID
            selectedModel = active.modelID
        }
    }

    // MARK: Selection

    var currentProvider: CatalogProvider? {
        providers.first { $0.id == selectedProviderID } ?? providers.first
    }

    var currentModels: [CatalogModel] {
        currentProvider?.modelDetails ?? []
    }

    var currentModel: CatalogModel? {
        currentModels.first { $0.id == selectedModel }
    }

    var providerAvailable: Bool {
        currentProvider?.available == true
    }

    private var activeIndex: Int? {
        conversations.firstIndex { $0.id == activeConversationID }
    }

    var activeConversation: PlaygroundConversation? {
        guard let index = activeIndex else { return nil }
        return conversations[index]
    }

    var messages: [PlaygroundMessage] {
        guard let index = activeIndex else { return [] }
        return conversations[index].messages
    }

    // MARK: Lifecycle / polling

    func start(serverURL: String) {
        if self.serverURL == serverURL, loadTask != nil { return }
        stopPolling()
        self.serverURL = serverURL
        guard let base = URL(string: serverURL) else {
            providersError = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        loadTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.loadCatalog(client: client)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }

    func stopPolling() {
        loadTask?.cancel()
        loadTask = nil
    }

    /// Full shutdown; only used when the app terminates (the model lives in the
    /// app delegate so conversations survive view switches).
    func shutdown() {
        stopPolling()
        streamTask?.cancel()
        streamTask = nil
        streaming = false
        save()
    }

    func refresh(serverURL: String) {
        guard let base = URL(string: serverURL) else { return }
        let client = APIClient(baseURL: base)
        Task { [weak self] in
            await self?.loadCatalog(client: client)
        }
    }

    private func loadCatalog(client: APIClient) async {
        do {
            let catalog: ModelCatalogResponse = try await client.get("api/ai/playground/models", timeout: 20)
            providers = catalog.providers
            providersError = nil
            syncSelection()
        } catch {
            providersError = error.localizedDescription
        }
    }

    func selectProvider(_ id: String) {
        selectedProviderID = id
        selectedModel = ""
        syncSelection()
        updateConversationSelection()
    }

    func selectModel(_ id: String) {
        selectedModel = id
        updateConversationSelection()
    }

    /// Used by the Model Manager sheet's "Use in Playground".
    func use(providerID: String, modelID: String) {
        selectedProviderID = providerID
        selectedModel = modelID
        syncSelection(keepModel: true)
        updateConversationSelection()
    }

    private func syncSelection(keepModel: Bool = false) {
        if !providers.contains(where: { $0.id == selectedProviderID }), let first = providers.first {
            selectedProviderID = first.id
            if !keepModel { selectedModel = "" }
        }
        guard let provider = providers.first(where: { $0.id == selectedProviderID }) else { return }
        let ids = (provider.modelDetails ?? []).map(\.id)
        if !ids.contains(selectedModel) {
            if let preferred = provider.defaultModel, ids.contains(preferred) {
                selectedModel = preferred
            } else {
                selectedModel = ids.first ?? ""
            }
        }
    }

    private func updateConversationSelection() {
        guard let index = activeIndex else { return }
        conversations[index].providerID = selectedProviderID
        conversations[index].modelID = selectedModel
        save()
    }

    // MARK: Conversations

    func newConversation() {
        if let active = activeConversation, active.messages.isEmpty {
            activeConversationID = active.id
            return
        }
        var conversation = PlaygroundConversation(providerID: selectedProviderID, modelID: selectedModel)
        conversation.title = "New conversation"
        conversations.append(conversation)
        activeConversationID = conversation.id
        error = nil
        streamedChunks = 0
        save()
    }

    func selectConversation(_ id: UUID) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        saveActiveMetrics()
        activeConversationID = id
        error = nil
        if let conversation = conversations.first(where: { $0.id == id }) {
            if providers.contains(where: { $0.id == conversation.providerID }) {
                selectedProviderID = conversation.providerID
            }
            selectedModel = conversation.modelID
            syncSelection(keepModel: true)
        }
        save()
    }

    func beginRename(_ id: UUID) {
        guard let conversation = conversations.first(where: { $0.id == id }) else { return }
        renamingID = id
        renameText = conversation.title
    }

    func commitRename() {
        guard let id = renamingID, let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            conversations[index].title = title
            conversations[index].updatedAt = Date()
            save()
        }
        renamingID = nil
    }

    func deleteConversation(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        if activeConversationID == id {
            activeConversationID = conversations.last?.id
            if let active = activeConversation {
                if providers.contains(where: { $0.id == active.providerID }) {
                    selectedProviderID = active.providerID
                }
                selectedModel = active.modelID
                syncSelection(keepModel: true)
            }
        }
        deletingID = nil
        if conversations.isEmpty {
            newConversation()
        }
        save()
    }

    private func closeDangling() {
        if conversations.isEmpty {
            newConversation()
        } else if activeConversationID == nil || !conversations.contains(where: { $0.id == activeConversationID }) {
            activeConversationID = conversations.last?.id
        }
    }

    // MARK: Sending

    func send(serverURL: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !streaming else { return }
        guard let base = URL(string: serverURL) else {
            error = "The server address is not valid."
            return
        }
        guard let provider = currentProvider else {
            error = "No chat provider is available."
            return
        }
        guard provider.available == true else {
            error = provider.error ?? "\(provider.name) is not available."
            return
        }
        guard !selectedModel.isEmpty else {
            error = "Pick a model for \(provider.name)."
            return
        }
        closeDangling()
        guard let index = activeIndex else { return }
        input = ""
        error = nil
        streamedChunks = 0
        if conversations[index].title == "New conversation" {
            let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
            conversations[index].title = firstLine.count > 46
                ? String(firstLine.prefix(45)).trimmingCharacters(in: .whitespaces) + "…"
                : firstLine
        }
        conversations[index].providerID = provider.id
        conversations[index].modelID = selectedModel
        conversations[index].messages.append(PlaygroundMessage(role: "user", content: text))
        let messageIndex = conversations[index].messages.count
        conversations[index].messages.append(PlaygroundMessage(role: "assistant", content: ""))
        conversations[index].updatedAt = Date()
        streaming = true
        streamStartedAt = Date()
        save()

        let context = conversations[index].messages.dropLast().suffix(12).map {
            ["role": $0.role, "content": $0.content]
        }
        let conversationID = conversations[index].id
        let providerID = provider.id
        let modelID = selectedModel
        let baseSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let system: String
        if artifactMode {
            system = baseSystem.isEmpty
                ? PlaygroundModel.artifactInstruction
                : baseSystem + "\n\n" + PlaygroundModel.artifactInstruction
        } else {
            system = baseSystem
        }
        artifactMode = false
        let temperature = self.temperature
        let maxTokens = self.maxTokens
        let thinking = self.thinking && provider.kind == "omlx"
        streamTask = Task { [weak self] in
            await self?.stream(
                base: base,
                conversationID: conversationID,
                messageIndex: messageIndex,
                providerID: providerID,
                modelID: modelID,
                context: context,
                system: system,
                temperature: temperature,
                maxTokens: maxTokens,
                thinking: thinking
            )
        }
    }

    func cancelStreaming() {
        streamTask?.cancel()
        streamTask = nil
        streaming = false
        finishStreamingMetrics()
        save()
    }

    func clearActiveConversation() {
        cancelStreaming()
        guard let index = activeIndex else { return }
        conversations[index].messages.removeAll()
        conversations[index].title = "New conversation"
        conversations[index].updatedAt = Date()
        error = nil
        save()
    }

    private func location(of conversationID: UUID, messageIndex: Int) -> (Int, Int)? {
        guard let ci = conversations.firstIndex(where: { $0.id == conversationID }),
              conversations[ci].messages.indices.contains(messageIndex) else { return nil }
        return (ci, messageIndex)
    }

    private func stream(base: URL,
                        conversationID: UUID,
                        messageIndex: Int,
                        providerID: String,
                        modelID: String,
                        context: [[String: String]],
                        system: String,
                        temperature: Double,
                        maxTokens: Int,
                        thinking: Bool) async {
        defer {
            streaming = false
            finishStreamingMetrics()
            save()
        }
        var request = URLRequest(url: base.appendingPathComponent("api/ai/playground/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 600
        let body = PlaygroundRequest(
            provider: providerID,
            model: modelID,
            messages: context,
            system: system,
            temperature: temperature,
            maxTokens: maxTokens,
            thinking: thinking
        )
        do {
            request.httpBody = try JSONEncoder().encode(body)
        } catch {
            self.error = "Cannot build the request."
            markFailed(conversationID: conversationID, messageIndex: messageIndex)
            return
        }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                error = "The server did not answer."
                markFailed(conversationID: conversationID, messageIndex: messageIndex)
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                var data = Data()
                for try await line in bytes.lines {
                    data.append(Data(line.utf8))
                    if data.count > 8192 { break }
                }
                error = APIClient.serverMessage(from: data) ?? "The server replied with HTTP \(http.statusCode)."
                markFailed(conversationID: conversationID, messageIndex: messageIndex)
                return
            }
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let data = payload.data(using: .utf8),
                      let chunk = try? decoder.decode(PlaygroundChunk.self, from: data) else { continue }
                if let serverError = chunk.error {
                    error = serverError
                    markFailed(conversationID: conversationID, messageIndex: messageIndex)
                    break
                }
                if let usage = chunk.usage, let tokens = usage.completionTokens {
                    if let loc = location(of: conversationID, messageIndex: messageIndex) {
                        conversations[loc.0].messages[loc.1].completionTokens = tokens
                    }
                }
                guard let delta = chunk.choices?.first?.delta else { continue }
                if let thought = delta.reasoningContent ?? delta.reasoning, !thought.isEmpty {
                    if let loc = location(of: conversationID, messageIndex: messageIndex) {
                        conversations[loc.0].messages[loc.1].reasoning += thought
                    }
                }
                if let content = delta.content, !content.isEmpty {
                    if let loc = location(of: conversationID, messageIndex: messageIndex) {
                        conversations[loc.0].messages[loc.1].content += content
                    }
                    streamedChunks += 1
                }
            }
        } catch is CancellationError {
            // The user stopped it: keep the partial answer.
        } catch {
            if (error as NSError).code == NSURLErrorCancelled { return }
            self.error = error.localizedDescription
            markFailed(conversationID: conversationID, messageIndex: messageIndex)
        }
    }

    private func markFailed(conversationID: UUID, messageIndex: Int) {
        guard let loc = location(of: conversationID, messageIndex: messageIndex) else { return }
        conversations[loc.0].messages[loc.1].failed = true
    }

    private func finishStreamingMetrics() {
        guard let index = activeIndex, let started = streamStartedAt else { return }
        guard let lastIndex = conversations[index].messages.indices.last,
              conversations[index].messages[lastIndex].role == "assistant" else {
            streamStartedAt = nil
            return
        }
        let duration = max(Date().timeIntervalSince(started), 0.001)
        conversations[index].messages[lastIndex].durationSeconds = duration
        if let tokens = conversations[index].messages[lastIndex].completionTokens, tokens > 0 {
            conversations[index].messages[lastIndex].tokensPerSecond = Double(tokens) / duration
        }
        conversations[index].updatedAt = Date()
        streamStartedAt = nil
    }

    private func saveActiveMetrics() {
        // Metrics are written continuously while streaming; nothing extra is
        // needed before switching conversations beyond stopping the timer.
        streamStartedAt = streamStartedAt
    }

    // MARK: Persistence (Application Support/Cruscotto/playground.json)

    private var storeURL: URL {
        if let savedURL { return savedURL }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("Cruscotto", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("playground.json")
        savedURL = url
        return url
    }

    private struct StoredState: Codable {
        var conversations: [PlaygroundConversation]
        var activeConversationID: UUID?
    }

    func save() {
        let state = StoredState(conversations: conversations, activeConversationID: activeConversationID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(StoredState.self, from: data) else { return }
        conversations = state.conversations
        activeConversationID = state.activeConversationID
    }
}

private struct PlaygroundRequest: Encodable {
    let provider: String
    let model: String
    let messages: [[String: String]]
    let system: String
    let temperature: Double
    let maxTokens: Int
    let thinking: Bool

    enum CodingKeys: String, CodingKey {
        case provider, model, messages, system, temperature, thinking
        case maxTokens = "max_tokens"
    }
}

private struct PlaygroundChunk: Decodable {
    let error: String?
    let choices: [Choice]?
    let usage: Usage?

    struct Choice: Decodable {
        let delta: Delta?
    }

    struct Delta: Decodable {
        let content: String?
        let reasoningContent: String?
        let reasoning: String?
    }

    struct Usage: Decodable {
        let promptTokens: Int?
        let completionTokens: Int?
    }
}
