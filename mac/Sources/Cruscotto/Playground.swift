import Foundation
import Combine

struct ChatProvider: Decodable, Identifiable, Equatable {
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
}

struct ChatProvidersResponse: Decodable {
    let providers: [ChatProvider]
}

struct PlaygroundMessage: Identifiable, Equatable {
    let id = UUID()
    let role: String
    var content: String
    var reasoning: String = ""
    var failed: Bool = false

    init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}

/// Plain chat: provider + model picker, no machine context, no diagnostic modes.
/// Deliberately independent of CopilotViewModel so the two surfaces cannot
/// leak behaviour into each other.
@MainActor
final class PlaygroundModel: ObservableObject {
    @Published var providers: [ChatProvider] = []
    @Published var providersError: String?
    @Published var selectedProviderID = "omlx"
    @Published var selectedModel = ""
    @Published var messages: [PlaygroundMessage] = []
    @Published var input = ""
    @Published var streaming = false
    @Published var error: String?
    @Published var systemPrompt = ""
    @Published var temperature = 0.7
    @Published var maxTokens = 1024

    private var loadTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var serverURL: String?
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    var currentProvider: ChatProvider? {
        providers.first { $0.id == selectedProviderID } ?? providers.first
    }

    var currentModels: [String] {
        currentProvider?.models ?? []
    }

    var providerAvailable: Bool {
        currentProvider?.available == true
    }

    func start(serverURL: String) {
        if self.serverURL == serverURL, loadTask != nil { return }
        stop()
        self.serverURL = serverURL
        guard let base = URL(string: serverURL) else {
            providersError = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        loadTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.loadProviders(client: client)
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        streamTask?.cancel()
        streamTask = nil
        streaming = false
    }

    func refreshProviders(serverURL: String) {
        guard let base = URL(string: serverURL) else { return }
        let client = APIClient(baseURL: base)
        Task { [weak self] in
            await self?.loadProviders(client: client)
        }
    }

    private func loadProviders(client: APIClient) async {
        do {
            let fetched: ChatProvidersResponse = try await client.get("api/ai/providers", timeout: 15)
            providers = fetched.providers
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
    }

    func selectModel(_ id: String) {
        selectedModel = id
    }

    private func syncSelection() {
        if !providers.contains(where: { $0.id == selectedProviderID }), let first = providers.first {
            selectedProviderID = first.id
        }
        guard let provider = providers.first(where: { $0.id == selectedProviderID }) else { return }
        let models = provider.models ?? []
        if !models.contains(selectedModel) {
            if let preferred = provider.defaultModel, models.contains(preferred) {
                selectedModel = preferred
            } else {
                selectedModel = models.first ?? ""
            }
        }
    }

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
        input = ""
        error = nil
        messages.append(PlaygroundMessage(role: "user", content: text))
        let index = messages.count
        messages.append(PlaygroundMessage(role: "assistant", content: ""))
        streaming = true

        let context = messages.dropLast().suffix(12).map {
            ["role": $0.role, "content": $0.content]
        }
        let providerID = provider.id
        let modelID = selectedModel
        let system = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let temperature = self.temperature
        let maxTokens = self.maxTokens
        streamTask = Task { [weak self] in
            await self?.stream(
                base: base,
                providerID: providerID,
                modelID: modelID,
                context: context,
                system: system,
                temperature: temperature,
                maxTokens: maxTokens,
                index: index
            )
        }
    }

    func cancelStreaming() {
        streamTask?.cancel()
        streamTask = nil
        streaming = false
    }

    func clear() {
        cancelStreaming()
        messages.removeAll()
        error = nil
    }

    private func stream(base: URL,
                        providerID: String,
                        modelID: String,
                        context: [[String: String]],
                        system: String,
                        temperature: Double,
                        maxTokens: Int,
                        index: Int) async {
        defer { streaming = false }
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
            maxTokens: maxTokens
        )
        do {
            request.httpBody = try JSONEncoder().encode(body)
        } catch {
            self.error = "Cannot build the request."
            messages[index].failed = true
            return
        }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                error = "The server did not answer."
                messages[index].failed = true
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                var data = Data()
                for try await line in bytes.lines {
                    data.append(Data(line.utf8))
                    if data.count > 8192 { break }
                }
                error = APIClient.serverMessage(from: data) ?? "The server replied with HTTP \(http.statusCode)."
                messages[index].failed = true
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
                    messages[index].failed = true
                    break
                }
                guard let delta = chunk.choices?.first?.delta else { continue }
                if let thought = delta.reasoningContent ?? delta.reasoning {
                    messages[index].reasoning += thought
                }
                if let content = delta.content {
                    messages[index].content += content
                }
            }
        } catch is CancellationError {
            // The user stopped it: keep the partial answer.
        } catch {
            if (error as NSError).code == NSURLErrorCancelled { return }
            self.error = error.localizedDescription
            messages[index].failed = true
        }
    }
}

private struct PlaygroundRequest: Encodable {
    let provider: String
    let model: String
    let messages: [[String: String]]
    let system: String
    let temperature: Double
    let maxTokens: Int

    enum CodingKeys: String, CodingKey {
        case provider, model, messages, system, temperature
        case maxTokens = "max_tokens"
    }
}

private struct PlaygroundChunk: Decodable {
    let error: String?
    let choices: [Choice]?

    struct Choice: Decodable {
        let delta: Delta?
    }

    struct Delta: Decodable {
        let content: String?
        let reasoningContent: String?
        let reasoning: String?
    }
}
