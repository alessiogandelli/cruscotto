import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ImageViewerItem: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let imagePath: String
    let prompt: String?
    let meta: String?

    static func == (lhs: ImageViewerItem, rhs: ImageViewerItem) -> Bool {
        lhs.id == rhs.id
    }
}

/// Full-screen image viewer window: borderless, covers the display, closes on
/// Esc, navigates with the arrow keys, supports fit/100% and download.
@MainActor
final class ImageViewerModel: ObservableObject {
    let items: [ImageViewerItem]
    let serverURL: String
    let onDownload: (ImageViewerItem) -> Void
    let onClose: () -> Void
    @Published var index: Int
    @Published var zoomed = false

    init(items: [ImageViewerItem],
         startIndex: Int,
         serverURL: String,
         onDownload: @escaping (ImageViewerItem) -> Void,
         onClose: @escaping () -> Void) {
        self.items = items
        self.serverURL = serverURL
        self.onDownload = onDownload
        self.onClose = onClose
        self.index = min(max(startIndex, 0), max(items.count - 1, 0))
    }

    var current: ImageViewerItem? {
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }

    var imageURL: URL? {
        guard let current else { return nil }
        if current.imagePath.hasPrefix("http://") || current.imagePath.hasPrefix("https://") {
            return URL(string: current.imagePath)
        }
        guard let base = URL(string: serverURL) else { return nil }
        return URL(string: current.imagePath, relativeTo: base)?.absoluteURL
    }

    func previous() {
        guard index > 0 else { return }
        index -= 1
        zoomed = false
    }

    func next() {
        guard index < items.count - 1 else { return }
        index += 1
        zoomed = false
    }

    func toggleZoom() {
        zoomed.toggle()
    }
}

final class ViewerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class ImageViewerWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: ImageViewerModel

    init(items: [ImageViewerItem],
         startIndex: Int,
         serverURL: String,
         onDownload: @escaping (ImageViewerItem) -> Void) {
        var closeHandler: (() -> Void)?
        let model = ImageViewerModel(
            items: items,
            startIndex: startIndex,
            serverURL: serverURL,
            onDownload: onDownload,
            onClose: { closeHandler?() }
        )
        self.model = model
        super.init()
        closeHandler = { [weak self] in self?.close() }
    }

    func show() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = ViewerWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.isOpaque = true
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.delegate = self
        window.contentView = NSHostingView(rootView: AnyView(ImageViewerView(model: model)))
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct ImageViewerView: View {
    @ObservedObject var model: ImageViewerModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let item = model.current {
                ZoomableImageView(url: model.imageURL, zoomed: model.zoomed)
                    .id(item.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("No image")
                    .font(Theme.sans(14))
                    .foregroundStyle(.white.opacity(0.6))
            }

            // Top bar overlay
            VStack {
                HStack(spacing: 10) {
                    viewerButton("xmark", help: "Close (Esc)") { model.onClose() }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.current?.name ?? "")
                            .font(Theme.mono(11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let meta = model.current?.meta, !meta.isEmpty {
                            Text(meta)
                                .font(Theme.mono(9))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if model.items.count > 1 {
                        Text("\(model.index + 1) / \(model.items.count)")
                            .font(Theme.mono(10.5))
                            .foregroundStyle(.white.opacity(0.8))
                        viewerButton("chevron.left", help: "Previous (←)", disabled: model.index == 0) { model.previous() }
                        viewerButton("chevron.right", help: "Next (→)", disabled: model.index >= model.items.count - 1) { model.next() }
                    }
                    viewerButton(model.zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                 help: model.zoomed ? "Fit to screen" : "Actual size (100%)") { model.toggleZoom() }
                    viewerButton("square.and.arrow.down", help: "Download PNG") {
                        if let item = model.current { model.onDownload(item) }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(
                    LinearGradient(colors: [Color.black.opacity(0.75), Color.black.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                )
                Spacer()
                if let prompt = model.current?.prompt, !prompt.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Text(prompt)
                            .font(Theme.sans(11.5))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.black.opacity(0.62))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .frame(maxWidth: 760)
                    .padding(.bottom, 20)
                }
            }

            // Hidden keyboard shortcuts
            VStack(spacing: 0) {
                Button("") { model.onClose() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                Button("") { model.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                Button("") { model.next() }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func viewerButton(_ symbol: String, help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(disabled ? Color.white.opacity(0.3) : Color.white)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

private struct ZoomableImageView: View {
    let url: URL?
    let zoomed: Bool
    @StateObject private var loader = ImageLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                if zoomed {
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: image.size.width, height: image.size.height)
                    }
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 64)
                }
            } else if loader.failed {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22))
                    Text("Image unavailable")
                        .font(Theme.sans(12))
                }
                .foregroundStyle(.white.opacity(0.6))
            } else {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { loader.load(url: url) }
        .onChange(of: url) { _, value in loader.load(url: value) }
    }
}

/// Save panel + PNG download through the cruscotto proxy.
enum ImageDownloader {
    @MainActor
    static func download(serverURL: String, path: String, filename: String, completion: @escaping (String?) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Download image"
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        if let ext = (filename as NSString).pathExtension.isEmpty ? "png" : (filename as NSString).pathExtension as String?,
           let type = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [type]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard let url = resolveURL(serverURL: serverURL, path: path) else {
            completion("Invalid image address.")
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        Task { @MainActor in
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    completion("Server replied with HTTP \(code).")
                    return
                }
                try data.write(to: destination, options: .atomic)
                completion(nil)
            } catch {
                completion(error.localizedDescription)
            }
        }
    }

    @MainActor
    static func resolveURL(serverURL: String, path: String) -> URL? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        let base = serverURL.hasSuffix("/") ? String(serverURL.dropLast()) : serverURL
        let suffix = path.hasPrefix("/") ? path : "/" + path
        return URL(string: base + suffix)
    }
}
