import Foundation

// MARK: - /api/ai/status

struct AIStatusResponse: Decodable {
    let available: Bool
    let authenticated: Bool?
    let baseUrl: String?
    let error: String?
    let server: AIServerInfo?
    let modelActivity: [AIModelActivity]?
    let activeModel: String?
    let defaultModel: String?
    let loadedModels: [String]?
    let totals: AITotals?
    let version: String?
    let uptimeS: Double?
    let memory: AIMemory?
    let generatedAt: Double?
    let providers: [AIProvider]?
}

/// One local inference server, normalised by inference.py. oMLX has rich
/// counters; OpenAI-compatible servers (mlx_lm, vLLM) expose health and models.
struct AIProvider: Decodable, Identifiable {
    let id: String
    let name: String
    let kind: String?
    let baseUrl: String?
    let available: Bool?
    let authenticated: Bool?
    let error: String?
    let version: String?
    let activeModel: String?
    let loadedModels: [String]?
    let models: [String]?
    let uptimeS: Double?
    let process: AIProviderProcess?
    let totals: AITotals?
    let memory: AIMemory?
    let notes: String?
    let instances: [String]?
}

struct AIProviderProcess: Decodable {
    let pid: Int?
    let rssBytes: Double?
    let cpuPct: Double?
    let uptimeS: Double?
    let command: String?
}

struct AIServerInfo: Decodable {
    let status: String?
    let version: String?
    let uptimeSeconds: Double?
    let modelsDiscovered: Int?
    let modelsLoaded: Int?
    let modelsLoading: Int?
    let defaultModel: String?
    let loadedModels: [String]?
    let totalRequests: Int?
    let activeRequests: Int?
    let waitingRequests: Int?
    let totalPromptTokens: Int?
    let totalCompletionTokens: Int?
    let totalCachedTokens: Int?
    let cacheEfficiency: Double?
    let avgPrefillTps: Double?
    let avgGenerationTps: Double?
    let customKernels: [String: AIKernel]?
}

struct AIKernel: Decodable {
    let available: Bool?
    let importError: String?
}

struct AIModelActivity: Decodable, Identifiable {
    let id: String
    let actualSize: Double?
    let estimatedSize: Double?
    let idleSeconds: Double?
    let isLoading: Bool?
    let loadingElapsedSeconds: Double?
    let activeRequests: Int?
    let waitingRequests: Int?
    let pinned: Bool?
}

struct AITotals: Decodable {
    let requests: Int?
    let activeRequests: Int?
    let waitingRequests: Int?
    let promptTokens: Int?
    let completionTokens: Int?
    let cachedTokens: Int?
    let cacheEfficiency: Double?
    let avgGenerationTps: Double?
    let avgPrefillTps: Double?
}

struct AIMemory: Decodable {
    let usedBytes: Double?
    let maxBytes: Double?
    let pressureLevel: String?
    let softBytes: Double?
    let hardBytes: Double?
}

// MARK: - /api/ai/models

struct AIModelsResponse: Decodable {
    let models: [AIModel]
}

struct AIModel: Decodable, Identifiable {
    let id: String
    let displayName: String?
    let loaded: Bool?
    let isLoading: Bool?
    let isDefault: Bool?
    let isHidden: Bool?
    let engineType: String?
    let modelType: String?
    let actualSize: Double?
    let actualSizeFormatted: String?
    let estimatedSize: Double?
    let estimatedSizeFormatted: String?
    let contextLength: Double?
    let sourceRepoId: String?
    let pinned: Bool?
    let provider: String?
    let providerKind: String?
    let providerId: String?
}

// MARK: - /api/ai/usage

struct AIUsageResponse: Decodable {
    let range: String?
    let available: Bool?
    let start: String?
    let end: String?
    let timezone: String?
    let totals: AIUsageTotals?
    let models: [AIUsageModel]?
}

struct AIUsageTotals: Decodable {
    let requests: Int?
    let promptTokens: Int?
    let completionTokens: Int?
    let cachedTokens: Int?
    let prefillSeconds: Double?
    let generationSeconds: Double?
    let requestSeconds: Double?
    let timedRequests: Int?
    let totalTokens: Int?
    let cacheEfficiency: Double?
    let generationTps: Double?
    let prefillTps: Double?
    let averageRequestSeconds: Double?
}

struct AIUsageModel: Decodable, Identifiable {
    let modelId: String
    let requests: Int?
    let promptTokens: Int?
    let completionTokens: Int?
    let cachedTokens: Int?
    let totalTokens: Int?
    let cacheEfficiency: Double?
    let generationTps: Double?
    let prefillTps: Double?
    let averageRequestSeconds: Double?

    var id: String { modelId }
}
