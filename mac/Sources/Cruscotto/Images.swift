import Foundation
import Combine
import AppKit

@MainActor
final class ImagesModel: ObservableObject {
    @Published var available = false
    @Published var engineURL: String?
    @Published var engineError: String?
    @Published var job: ImageJob?
    @Published var models: [ImageModelInfo] = []
    @Published var gallery: [GalleryImage] = []
    @Published var galleryError: String?
    @Published var prompt = ""
    @Published var negativePrompt = ""
    @Published var selectedModelID = ""
    @Published var width = 1024
    @Published var height = 1024
    @Published var steps = 8
    @Published var seedText = ""
    @Published var busy = false
    @Published var actionError: String?
    @Published var selectedImageName: String?
    @Published var pendingDelete: String?

    private var client: APIClient?
    private var pollTask: Task<Void, Never>?
    private var serverURL: String?
    private var viewerController: ImageViewerWindowController?

    // MARK: Full-screen viewer and downloads

    private func encodedName(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
    }

    private func galleryMetaText(_ item: GalleryImage) -> String? {
        guard let meta = item.meta else { return nil }
        let parts = [
            meta.model,
            (meta.width != nil && meta.height != nil) ? "\(meta.width ?? 0) × \(meta.height ?? 0)" : nil,
            meta.generationTimeSeconds.map { String(format: "%.1f s", $0) },
            meta.seed.map { "seed \(String(format: "%.0f", $0))" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func galleryViewerItems() -> [ImageViewerItem] {
        gallery.map { item in
            ImageViewerItem(
                name: item.name,
                imagePath: item.proxyUrl ?? "/api/images/file/" + encodedName(item.name),
                prompt: item.meta?.prompt,
                meta: galleryMetaText(item)
            )
        }
    }

    private func makeViewer(items: [ImageViewerItem], startIndex: Int, serverURL: String) {
        guard !items.isEmpty else { return }
        viewerController?.close()
        let controller = ImageViewerWindowController(
            items: items,
            startIndex: startIndex,
            serverURL: serverURL,
            onDownload: { [weak self] item in
                self?.download(item: item, serverURL: serverURL)
            }
        )
        viewerController = controller
        controller.show()
    }

    func openGalleryViewer(at index: Int, serverURL: String) {
        let items = galleryViewerItems()
        guard items.indices.contains(index) else { return }
        makeViewer(items: items, startIndex: index, serverURL: serverURL)
    }

    func openJobViewer(serverURL: String) {
        let items = galleryViewerItems()
        guard let job = job, let image = job.image, !image.isEmpty, job.status == "done" else {
            if !items.isEmpty { makeViewer(items: items, startIndex: 0, serverURL: serverURL) }
            return
        }
        if let index = items.firstIndex(where: { $0.name == image }) {
            makeViewer(items: items, startIndex: index, serverURL: serverURL)
            return
        }
        var metaParts = [job.modelLabel ?? job.model]
        if let width = job.width, let height = job.height { metaParts.append("\(width) × \(height)") }
        if let steps = job.steps { metaParts.append("\(steps) steps") }
        if let elapsed = job.elapsed { metaParts.append(String(format: "%.1f s", elapsed)) }
        let jobItem = ImageViewerItem(
            name: image,
            imagePath: "/api/images/file/" + encodedName(image),
            prompt: job.prompt,
            meta: metaParts.compactMap { $0 }.joined(separator: " · ")
        )
        makeViewer(items: [jobItem] + items, startIndex: 0, serverURL: serverURL)
    }

    func download(item: ImageViewerItem, serverURL: String) {
        actionError = nil
        ImageDownloader.download(serverURL: serverURL, path: item.imagePath, filename: item.name) { [weak self] error in
            Task { @MainActor in
                if let error { self?.actionError = "Download failed: \(error)" }
            }
        }
    }

    func downloadGallery(_ item: GalleryImage, serverURL: String) {
        let path = item.proxyUrl ?? "/api/images/file/" + encodedName(item.name)
        download(item: ImageViewerItem(name: item.name, imagePath: path, prompt: nil, meta: nil), serverURL: serverURL)
    }

    func downloadJobImage(_ job: ImageJob, serverURL: String) {
        guard let image = job.image, !image.isEmpty else { return }
        let path = "/api/images/file/" + encodedName(image)
        download(item: ImageViewerItem(name: image, imagePath: path, prompt: nil, meta: nil), serverURL: serverURL)
    }

    func start(serverURL: String) {
        if self.serverURL == serverURL, pollTask != nil { return }
        stop()
        self.serverURL = serverURL
        guard let base = URL(string: serverURL) else {
            engineError = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        self.client = client
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay = await self?.poll(client: client) ?? 5_000_000_000
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh(serverURL: String) {
        guard let base = URL(string: serverURL) else { return }
        let client = APIClient(baseURL: base)
        self.client = client
        Task { [weak self] in
            _ = await self?.poll(client: client, refreshLists: true)
        }
    }

    /// One poll cycle; returns the delay before the next one.
    private func poll(client: APIClient, refreshLists: Bool = false) async -> UInt64 {
        var wantLists = refreshLists
        do {
            let status: ImageJob = try await client.get("api/images/status", timeout: 6)
            if status.available == false {
                // Engine offline: keep the last known job/result on screen.
                available = false
                busy = false
                if let url = status.engineUrl, !url.isEmpty { engineURL = url }
                if let message = status.error, !message.isEmpty { engineError = message }
            } else {
                let wasAvailable = available
                let wasActive = job?.isActive ?? false
                let previous = job
                apply(status)
                if available && (!wasAvailable || previous?.id != status.id) {
                    wantLists = true
                }
                if wasActive && !status.isActive {
                    wantLists = true
                }
                if let previous, previous.isActive, !status.isActive {
                    selectedImageName = nil
                }
            }
        } catch {
            available = false
            engineError = error.localizedDescription
            busy = false
        }
        if wantLists {
            await loadLists(client: client)
        }
        return busy ? 1_000_000_000 : 5_000_000_000
    }

    private func apply(_ status: ImageJob) {
        job = status
        if let flag = status.available {
            available = flag
        }
        if let url = status.engineUrl, !url.isEmpty {
            engineURL = url
        }
        if status.available == true {
            engineError = nil
        } else if let message = status.error, !message.isEmpty {
            engineError = message
        }
        busy = status.isActive || (status.available == nil && busy)
        if status.status != nil {
            busy = status.isActive
        }
    }

    private func loadLists(client: APIClient) async {
        do {
            let response: ImageModelsResponse = try await client.get("api/images/models", timeout: 6)
            let loaded = response.models ?? []
            models = loaded
            if response.available == false, let error = response.error {
                engineError = error
            }
            if !loaded.contains(where: { $0.id == selectedModelID }) {
                selectedModelID = loaded.first(where: { $0.available == true })?.id ?? loaded.first?.id ?? ""
            }
        } catch {
            galleryError = error.localizedDescription
        }
        do {
            let response: ImageGalleryResponse = try await client.get("api/images/gallery", timeout: 10)
            gallery = response.images ?? []
            galleryError = nil
        } catch {
            galleryError = error.localizedDescription
        }
    }

    var currentModel: ImageModelInfo? {
        models.first { $0.id == selectedModelID } ?? models.first
    }

    var selectedGalleryImage: GalleryImage? {
        guard let selectedImageName else { return nil }
        return gallery.first { $0.name == selectedImageName }
    }

    func generate() {
        guard !busy else { return }
        guard available else {
            actionError = engineError ?? "The image engine is not available."
            return
        }
        guard let client else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            actionError = "Write a prompt first."
            return
        }
        let seedTrim = seedText.trimmingCharacters(in: .whitespacesAndNewlines)
        var seed: Int?
        if !seedTrim.isEmpty {
            guard let value = Int(seedTrim), value >= 0, value <= 4_294_967_295 else {
                actionError = "Seed must be an integer between 0 and 4294967295, or empty for random."
                return
            }
            seed = value
        }
        let negative = negativePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        actionError = nil
        selectedImageName = nil
        let request = ImageGenerateRequest(
            model: selectedModelID,
            prompt: text,
            negativePrompt: negative.isEmpty ? nil : negative,
            width: width,
            height: height,
            steps: steps,
            seed: seed
        )
        let baseURL = client
        Task { [weak self] in
            do {
                let response: ImageGenerateResponse = try await baseURL.post("api/images/generate", body: request, timeout: 15)
                if let job = response.job {
                    self?.apply(job)
                    self?.busy = true
                    self?.restartPolling()
                }
            } catch {
                self?.actionError = error.localizedDescription
            }
        }
    }

    /// Start a fresh poll loop so progress is observed immediately after a
    /// generate/cancel request instead of waiting for the idle sleep to end.
    private func restartPolling() {
        let url = serverURL
        pollTask?.cancel()
        pollTask = nil
        if let url { start(serverURL: url) }
    }

    func cancel() {
        guard let client, busy else { return }
        actionError = nil
        Task { [weak self] in
            do {
                let _: ImageActionResponse = try await client.post("api/images/cancel", body: ImageEmptyRequest(), timeout: 8)
                self?.restartPolling()
            } catch {
                self?.actionError = error.localizedDescription
            }
        }
    }

    func delete(name: String) {
        guard let client else { return }
        actionError = nil
        Task { [weak self] in
            do {
                let _: ImageActionResponse = try await client.post("api/images/delete", body: ImageDeleteRequest(name: name), timeout: 8)
                self?.gallery.removeAll { $0.name == name }
                if self?.selectedImageName == name { self?.selectedImageName = nil }
            } catch {
                self?.actionError = error.localizedDescription
            }
        }
    }
}

/// Loads PNG bytes from the cruscotto proxy into an NSImage, with a small cache.
@MainActor
final class ImageLoader: ObservableObject {
    @Published var image: NSImage?
    @Published var failed = false
    private static let cache = NSCache<NSString, NSImage>()
    private var loadedKey: String?

    func load(url: URL?) {
        guard let url else {
            image = nil
            failed = false
            loadedKey = nil
            return
        }
        let rawKey = url.absoluteString
        let key = rawKey as NSString
        if let cached = Self.cache.object(forKey: key) {
            image = cached
            failed = false
            loadedKey = rawKey
            return
        }
        if loadedKey == rawKey {
            return
        }
        loadedKey = rawKey
        image = nil
        failed = false
        Task { [weak self] in
            do {
                var request = URLRequest(url: url)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let nsImage = NSImage(data: data) else {
                    self?.failed = true
                    return
                }
                Self.cache.setObject(nsImage, forKey: key)
                self?.image = nsImage
            } catch {
                self?.failed = true
            }
        }
    }
}
