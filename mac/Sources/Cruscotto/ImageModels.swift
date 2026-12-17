import Foundation

// MARK: - /api/images/status

struct ImageJob: Decodable {
    let available: Bool?
    let engineUrl: String?
    let error: String?
    let id: String?
    let status: String?
    let message: String?
    let model: String?
    let modelLabel: String?
    let prompt: String?
    let negativePrompt: String?
    let width: Int?
    let height: Int?
    let steps: Int?
    let seed: Double?
    let step: Int?
    let totalSteps: Int?
    let percent: Double?
    let elapsed: Double?
    let image: String?
    let imageUrl: String?
    let previewUrl: String?

    var isActive: Bool {
        status == "loading" || status == "running"
    }
}

// MARK: - /api/images/models

struct ImageModelsResponse: Decodable {
    let available: Bool?
    let engineUrl: String?
    let error: String?
    let models: [ImageModelInfo]?
}

struct ImageModelInfo: Decodable, Identifiable {
    let id: String
    let label: String?
    let short: String?
    let subtitle: String?
    let note: String?
    let available: Bool?
}

// MARK: - /api/images/gallery

struct ImageGalleryResponse: Decodable {
    let available: Bool?
    let engineUrl: String?
    let error: String?
    let images: [GalleryImage]?
}

struct GalleryImage: Decodable, Identifiable {
    let name: String
    let url: String?
    let proxyUrl: String?
    let size: Double?
    let mtime: Double?
    let meta: GalleryMeta?

    var id: String { name }
}

struct GalleryMeta: Decodable {
    let prompt: String?
    let negativePrompt: String?
    let seed: Double?
    let steps: Int?
    let width: Int?
    let height: Int?
    let generationTimeSeconds: Double?
    let model: String?
}

// MARK: - requests / responses

struct ImageGenerateRequest: Encodable {
    let model: String
    let prompt: String
    let negativePrompt: String?
    let width: Int
    let height: Int
    let steps: Int
    let seed: Int?

    enum CodingKeys: String, CodingKey {
        case model, prompt, width, height, steps, seed
        case negativePrompt = "negative_prompt"
    }
}

struct ImageGenerateResponse: Decodable {
    let job: ImageJob?
}

struct ImageDeleteRequest: Encodable {
    let name: String
}

struct ImageActionResponse: Decodable {
    let ok: Bool?
}

struct ImageEmptyRequest: Encodable {}
