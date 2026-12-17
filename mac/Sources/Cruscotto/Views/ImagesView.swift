import SwiftUI
import AppKit

struct ImagesView: View {
    let store: Store
    @StateObject private var model = ImagesModel()

    private let sizePresets: [(label: String, width: Int, height: Int)] = [
        ("512 × 512", 512, 512),
        ("768 × 768", 768, 768),
        ("1024 × 1024", 1024, 1024),
        ("1024 × 768", 1024, 768),
        ("768 × 1024", 768, 1024),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !model.available, !(model.engineError ?? "").isEmpty {
                    ErrorNote(title: "Image engine unavailable", message: offlineMessage)
                }
                HStack(alignment: .top, spacing: 14) {
                    composerPanel
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    resultPanel
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                galleryPanel
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .background(Theme.bg)
        .onAppear { model.start(serverURL: store.serverURLString) }
        .onDisappear { model.stop() }
        .onChange(of: store.serverURLString) { _, value in model.start(serverURL: value) }
        .confirmationDialog(
            "Delete this image?",
            isPresented: Binding(
                get: { model.pendingDelete != nil },
                set: { if !$0 { model.pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let name = model.pendingDelete {
                Button("Delete \(name)", role: .destructive) {
                    model.delete(name: name)
                    model.pendingDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
        } message: {
            Text("The PNG and its metadata are removed from image-studio's gallery.")
        }
    }

    private var offlineMessage: String {
        let engine = model.engineURL ?? "http://127.0.0.1:8899"
        let error = model.engineError ?? "Not reachable."
        return "\(error) Engine address: \(engine). Start image-studio on the machine that hosts the engine; this view reconnects automatically."
    }

    // MARK: - Composer

    private var composerPanel: some View {
        Panel("Generate", subtitle: "Local image engine · one job at a time") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("Prompt")
                    TextField("Describe the image…", text: $model.prompt, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.sans(12))
                        .lineLimit(3...7)
                }
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("Negative prompt (optional)")
                    TextField("Things to avoid…", text: $model.negativePrompt, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .font(Theme.sans(11))
                        .lineLimit(1...2)
                }

                VStack(alignment: .leading, spacing: 5) {
                    fieldLabel("Model")
                    if model.models.isEmpty {
                        Text(model.available ? "Reading models…" : "No models available.")
                            .font(Theme.sans(10.5))
                            .foregroundStyle(Theme.muted2)
                    } else {
                        HStack(spacing: 8) {
                            ForEach(model.models) { item in
                                modelCard(item)
                            }
                        }
                        if let current = model.currentModel {
                            let detail = [current.subtitle, current.note].compactMap { $0 }.joined(separator: " · ")
                            if !detail.isEmpty {
                                Text(detail)
                                    .font(Theme.sans(9.5))
                                    .foregroundStyle(Theme.muted2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        fieldLabel("Size")
                        Picker("Size", selection: sizeBinding) {
                            ForEach(sizePresets, id: \.label) { preset in
                                Text(preset.label).tag(preset.label)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 120)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        fieldLabel("Steps")
                        Stepper(value: $model.steps, in: 2...50) {
                            Text("\(model.steps)")
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.text2)
                        }
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        fieldLabel("Seed")
                        TextField("random", text: $model.seedText)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.mono(11))
                            .frame(width: 130)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    Button {
                        model.generate()
                    } label: {
                        Label("Generate", systemImage: "wand.and.stars")
                            .font(Theme.sans(11.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(model.busy || !model.available || model.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        model.cancel()
                    } label: {
                        Label("Cancel", systemImage: "stop.fill")
                            .font(Theme.sans(11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!model.busy)
                    Spacer()
                    if let job = model.job, job.isActive {
                        Text("\(String(format: "%.0f", job.percent ?? 0))% · \(String(format: "%.1f", job.elapsed ?? 0)) s")
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.muted)
                    }
                }

                if let message = model.actionError, !message.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(Theme.critical)
                        Text(message)
                            .font(Theme.sans(10))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let job = model.job, job.status != nil {
                    progressView(job)
                }
            }
        }
    }

    private func modelCard(_ item: ImageModelInfo) -> some View {
        let selected = item.id == model.selectedModelID
        let disabled = item.available == false
        return Button {
            model.selectedModelID = item.id
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.label ?? item.id)
                        .font(Theme.sans(11.5, weight: .semibold))
                        .foregroundStyle(selected ? Theme.text : Theme.text2)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.primary)
                    }
                }
                Text(item.subtitle ?? (item.available == true ? "Available" : "Not installed"))
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                    .lineLimit(1)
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
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .help(item.note ?? item.label ?? item.id)
    }

    private var sizeBinding: Binding<String> {
        Binding(
            get: { "\(model.width) × \(model.height)" },
            set: { value in
                if let preset = sizePresets.first(where: { $0.label == value }) {
                    model.width = preset.width
                    model.height = preset.height
                }
            }
        )
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.sans(10, weight: .medium))
            .foregroundStyle(Theme.muted2)
    }

    private func progressView(_ job: ImageJob) -> some View {
        let fraction = min(max((job.percent ?? 0) / 100, 0), 1)
        let status = job.status ?? ""
        let active = job.isActive
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if active {
                    ProgressView().controlSize(.mini)
                }
                Text(job.message ?? status)
                    .font(Theme.sans(10.5))
                    .foregroundStyle(status == "error" ? Theme.critical : Theme.text2)
                    .lineLimit(1)
                Spacer()
                if let step = job.step, let total = job.totalSteps, total > 0 {
                    Text("step \(step)/\(total)")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.muted2)
                }
                Text(String(format: "%.0f%%", (job.percent ?? 0)))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.muted)
                Text("\(String(format: "%.1f", job.elapsed ?? 0)) s")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.muted2)
            }
            GaugeBar(
                fraction: fraction,
                color: status == "error" ? Theme.critical : (status == "done" ? Theme.success : Theme.primary)
            )
        }
        .padding(.top, 2)
    }

    // MARK: - Result

    private var resultPanel: some View {
        Panel("Result", subtitle: resultSubtitle) {
            VStack(alignment: .leading, spacing: 10) {
                if let job = model.job, job.isActive {
                    resultCanvas {
                        if let preview = job.previewUrl {
                            ServerImageView(url: fullURL(preview))
                                .frame(maxWidth: .infinity, minHeight: 240, maxHeight: 380)
                        } else {
                            VStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for the first preview…")
                                    .font(Theme.sans(10.5))
                                    .foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth: .infinity, minHeight: 240, maxHeight: 380)
                        }
                    }
                } else if let job = model.job, job.status == "done" || job.status == "error" || job.status == "cancelled" {
                    if let image = job.image, !image.isEmpty, job.status == "done" {
                        let encoded = image.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? image
                        resultCanvas {
                            ZStack(alignment: .topTrailing) {
                                ServerImageView(url: fullURL("/api/images/file/" + encoded))
                                    .frame(maxWidth: .infinity, minHeight: 240, maxHeight: 380)
                                    .contentShape(Rectangle())
                                    .onTapGesture { model.openJobViewer(serverURL: store.serverURLString) }
                                HStack(spacing: 5) {
                                    overlayButton("arrow.up.left.and.arrow.down.right", help: "Open full screen") {
                                        model.openJobViewer(serverURL: store.serverURLString)
                                    }
                                    overlayButton("square.and.arrow.down", help: "Download PNG") {
                                        model.downloadJobImage(job, serverURL: store.serverURLString)
                                    }
                                }
                                .padding(8)
                            }
                        }
                    } else if job.status == "error" {
                        EmptyNote(text: "The last generation failed: \(job.message ?? "unknown error")")
                    } else {
                        EmptyNote(text: "The last generation was cancelled.")
                    }
                    KeyValueGrid(rows: jobRows(job))
                } else {
                    EmptyNote(text: "No image yet. Write a prompt and press Generate.")
                }
            }
        }
    }

    private func resultCanvas<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.deep)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.borderSoft, lineWidth: 1)
            )
    }

    private func overlayButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(Theme.surface.opacity(0.92))
                )
                .overlay(
                    Circle().strokeBorder(Theme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var resultSubtitle: String {
        if let job = model.job, let status = job.status, !status.isEmpty, status != "unavailable" {
            let modelName = job.modelLabel ?? job.model ?? "image engine"
            return "\(modelName) · \(status)"
        }
        return "Click the image to open it full screen"
    }

    private func jobRows(_ job: ImageJob) -> [(String, String)] {
        var rows: [(String, String)] = []
        if let model = job.modelLabel ?? job.model { rows.append(("Model", model)) }
        if let width = job.width, let height = job.height { rows.append(("Size", "\(width) × \(height)")) }
        if let steps = job.steps { rows.append(("Steps", "\(steps)")) }
        if let seed = job.seed { rows.append(("Seed", String(format: "%.0f", seed))) }
        if let elapsed = job.elapsed { rows.append(("Time", String(format: "%.1f s", elapsed))) }
        if let prompt = job.prompt, !prompt.isEmpty { rows.append(("Prompt", prompt)) }
        if let negative = job.negativePrompt, !negative.isEmpty { rows.append(("Negative", negative)) }
        return rows
    }

    // MARK: - Gallery

    private var galleryPanel: some View {
        Panel("Gallery", subtitle: "\(model.gallery.count) images saved by image-studio · click an image to open it full screen") {
            if let error = model.galleryError, model.gallery.isEmpty {
                ErrorNote(title: "Cannot list images", message: error)
            } else if model.gallery.isEmpty {
                EmptyNote(text: "No images yet. They appear here as soon as a generation finishes.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: 10)], spacing: 10) {
                        ForEach(Array(model.gallery.enumerated()), id: \.element.id) { index, item in
                            galleryCell(item, index: index)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 460)
            }
        }
    }

    private func galleryCell(_ item: GalleryImage, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                model.openGalleryViewer(at: index, serverURL: store.serverURLString)
            } label: {
                ServerImageView(url: fullURL(item.proxyUrl))
                    .frame(height: 124)
                    .frame(maxWidth: .infinity)
                    .background(Theme.deep)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.borderSoft, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Open \(item.name) full screen")

            HStack(spacing: 4) {
                Text(item.name)
                    .font(Theme.mono(8.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                iconButton("arrow.up.left.and.arrow.down.right", help: "Open full screen") {
                    model.openGalleryViewer(at: index, serverURL: store.serverURLString)
                }
                iconButton("square.and.arrow.down", help: "Download PNG") {
                    model.downloadGallery(item, serverURL: store.serverURLString)
                }
                iconButton("trash", help: "Delete \(item.name)") {
                    model.pendingDelete = item.name
                }
            }

            if let prompt = item.meta?.prompt, !prompt.isEmpty {
                Text(prompt)
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let meta = item.meta {
                let parts = [
                    meta.model,
                    (meta.width != nil && meta.height != nil) ? "\(meta.width ?? 0)×\(meta.height ?? 0)" : nil,
                    meta.generationTimeSeconds.map { String(format: "%.1f s", $0) },
                ].compactMap { $0 }
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · "))
                        .font(Theme.mono(8.5))
                        .foregroundStyle(Theme.muted2)
                        .lineLimit(1)
                }
            }
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - URLs

    private func fullURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return URL(string: path) }
        if let base = URL(string: store.serverURLString), let resolved = URL(string: path, relativeTo: base) {
            return resolved.absoluteURL
        }
        return nil
    }
}

/// Displays an image fetched from the cruscotto server (gallery, preview, result).
private struct ServerImageView: View {
    let url: URL?
    @StateObject private var loader = ImageLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if loader.failed {
                VStack(spacing: 4) {
                    Image(systemName: "photo")
                        .font(.system(size: 16))
                    Text("Image unavailable")
                        .font(Theme.sans(9.5))
                }
                .foregroundStyle(Theme.muted2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { loader.load(url: url) }
        .onChange(of: url) { _, value in loader.load(url: value) }
    }
}
