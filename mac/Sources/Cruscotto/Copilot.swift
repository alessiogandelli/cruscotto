import Foundation
import Combine

enum CopilotMode: String, CaseIterable, Identifiable {
    case chat
    case explain
    case diagnose

    var id: String { rawValue }

    var label: String {
        switch self {
        case .chat: return "Chat"
        case .explain: return "Explain"
        case .diagnose: return "Diagnose"
        }
    }

    var placeholder: String {
        switch self {
        case .chat: return "Ask about this Mac…"
        case .explain: return "What should I explain?"
        case .diagnose: return "What looks wrong?"
        }
    }
}

@MainActor
final class CopilotViewModel: ObservableObject {
    struct Message: Identifiable, Equatable {
        let id: UUID
        let role: String
        var content: String
        var reasoning: String = ""
        var failed: Bool = false

        init(role: String, content: String) {
            self.id = UUID()
            self.role = role
            self.content = content
        }
    }

    @Published var messages: [Message] = []
    @Published var input = ""
    @Published var streaming = false
    @Published var error: String?
    @Published var mode: CopilotMode = .chat
    @Published var thinking = false

    private var task: Task<Void, Never>?
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    func send(serverURL: String, rangeSeconds: Int) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !streaming else { return }
        input = ""
        error = nil
        messages.append(Message(role: "user", content: text))
        let index = messages.count
        messages.append(Message(role: "assistant", content: ""))
        streaming = true

        let context = messages.dropLast().suffix(12).map {
            ["role": $0.role, "content": $0.content]
        }
        let mode = self.mode
        let thinking = self.thinking
        task = Task { [weak self] in
            await self?.stream(
                serverURL: serverURL,
                rangeSeconds: rangeSeconds,
                mode: mode,
                thinking: thinking,
                context: context,
                index: index
            )
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        streaming = false
    }

    func clear() {
        stop()
        messages.removeAll()
        error = nil
    }

    private func stream(serverURL: String,
                        rangeSeconds: Int,
                        mode: CopilotMode,
                        thinking: Bool,
                        context: [[String: String]],
                        index: Int) async {
        defer { streaming = false }
        guard let base = URL(string: serverURL) else {
            error = "The server address is not valid."
            return
        }
        var request = URLRequest(url: base.appendingPathComponent("api/ai/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 600
        let body = ChatRequest(
            mode: mode.rawValue,
            messages: context,
            rangeSeconds: rangeSeconds,
            thinking: thinking,
            maxTokens: thinking ? 1600 : mode == .diagnose ? 800 : 600
        )
        do {
            request.httpBody = try JSONEncoder().encode(body)
        } catch {
            self.error = "Cannot build the request."
            return
        }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                error = "The server did not answer."
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                error = "The server replied with HTTP \(http.statusCode)."
                messages[index].failed = true
                return
            }
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let data = payload.data(using: .utf8),
                      let chunk = try? decoder.decode(ChatChunk.self, from: data) else { continue }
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

private struct ChatRequest: Encodable {
    let mode: String
    let messages: [[String: String]]
    let rangeSeconds: Int
    let thinking: Bool
    let maxTokens: Int

    enum CodingKeys: String, CodingKey {
        case mode, messages, thinking
        case rangeSeconds = "range_seconds"
        case maxTokens = "max_tokens"
    }
}

private struct ChatChunk: Decodable {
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
