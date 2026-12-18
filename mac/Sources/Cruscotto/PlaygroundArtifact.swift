import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

// MARK: - Artifact model

/// An HTML (or SVG) block produced by the model inside an answer. Artifacts are
/// derived from the message Markdown, so they need no extra storage: the
/// source stays inside `PlaygroundMessage.content`.
struct PlaygroundArtifact: Identifiable, Equatable {
    /// Stable identity: message id + block index, so preview state survives
    /// re-rendering while the answer streams.
    let id: String
    let language: String
    let source: String
    let title: String
    let closed: Bool

    var displayTitle: String {
        if !title.isEmpty { return title }
        return language == "svg" ? "SVG artifact" : "HTML artifact"
    }

    var languageLabel: String {
        language == "svg" ? "SVG" : "HTML"
    }

    var isSVG: Bool { language == "svg" }

    /// Document handed to the preview web view. SVG is wrapped in a neutral
    /// page so standalone fragments scale and center properly.
    var previewHTML: String {
        if isSVG {
            return """
            <!doctype html>
            <html><head><meta charset="utf-8"><style>
            html,body{margin:0;height:100%;background:#ffffff;display:flex;align-items:center;justify-content:center}
            svg{max-width:100%;max-height:100%}
            </style></head><body>\(source)</body></html>
            """
        }
        return source
    }

    static func make(source: String, language: String?, id: String, closed: Bool) -> PlaygroundArtifact? {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLanguage = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lang = rawLanguage.split(whereSeparator: { $0 == " " || $0 == "," || $0 == ";" }).first.map(String.init) ?? ""
        let languageIsArtifact = lang == "html" || lang == "htm" || lang == "svg"
        if trimmedSource.isEmpty && (!languageIsArtifact || closed) { return nil }

        let resolved: String
        switch lang {
        case "html", "htm":
            resolved = "html"
        case "svg":
            resolved = "svg"
        case "":
            let head = trimmedSource.lowercased().prefix(256)
            let looksLikeDocument = head.hasPrefix("<!doctype html")
                || head.hasPrefix("<html")
                || (head.hasPrefix("<!--") && (head.contains("<!doctype html") || head.contains("<html")))
            guard looksLikeDocument else { return nil }
            resolved = "html"
        default:
            return nil
        }
        let title = extractTitle(from: trimmedSource)
        return PlaygroundArtifact(id: id, language: resolved, source: source, title: title, closed: closed)
    }

    private static func extractTitle(from source: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<title[^>]*>(.*?)</title>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return "" }
        let ns = source as NSString
        guard let match = regex.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return "" }
        let raw = ns.substring(with: match.range(at: 1))
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.count > 60 ? String(collapsed.prefix(59)) + "…" : collapsed
    }
}

// MARK: - Export helpers

enum ArtifactExporter {
    static func fileExtension(for artifact: PlaygroundArtifact) -> String {
        artifact.isSVG ? "svg" : "html"
    }

    static func contentType(for artifact: PlaygroundArtifact) -> UTType {
        artifact.isSVG ? .svg : .html
    }

    static func fileName(for artifact: PlaygroundArtifact) -> String {
        let base = artifact.title.isEmpty ? "artifact" : artifact.title.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filtered = String(String.UnicodeScalarView(base.unicodeScalars.filter { allowed.contains($0) }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = (filtered.isEmpty ? "artifact" : filtered)
            .replacingOccurrences(of: " ", with: "-")
        return "\(slug.prefix(48)).\(fileExtension(for: artifact))"
    }

    /// Writes the artifact to a temporary folder so it can be opened in the
    /// user's browser. The raw source is written (not the preview wrapper).
    static func writeTemporary(_ artifact: PlaygroundArtifact) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cruscotto-artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(for: artifact))
        do {
            try artifact.source.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}

// MARK: - Inline card

struct PlaygroundArtifactCard: View {
    let artifact: PlaygroundArtifact

    @StateObject private var state = ArtifactCardState()

    private var generating: Bool { !artifact.closed }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            if generating {
                generatingBody
            } else {
                switch state.mode {
                case .preview:
                    HTMLPreviewView(html: artifact.previewHTML, reloadToken: state.reloadToken)
                        .frame(height: 400)
                        .frame(maxWidth: .infinity)
                    Rectangle().fill(Theme.borderSoft).frame(height: 1)
                    footer
                case .code:
                    PlaygroundCodeBlock(code: artifact.source, language: artifact.language)
                        .padding(8)
                }
            }
        }
        .background(Theme.deep)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
        .sheet(isPresented: $state.showExpanded) {
            ArtifactExpandedView(artifact: artifact)
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Theme.primary)
            Text(artifact.displayTitle)
                .font(Theme.sans(11, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Chip(text: artifact.languageLabel, tone: .neutral)
            Spacer(minLength: 6)
            if !generating {
                Picker("View", selection: $state.mode) {
                    Text("Preview").tag(ArtifactViewMode.preview)
                    Text("Code").tag(ArtifactViewMode.code)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: 148)
                .help("Switch between rendered preview and source")

                iconButton("arrow.clockwise", help: "Reload preview") {
                    state.reloadToken += 1
                }
                iconButton(state.copied ? "checkmark" : "doc.on.doc", help: state.copied ? "Copied" : "Copy source") {
                    copySource()
                }
                iconButton("arrow.up.left.and.arrow.down.right", help: "Open full view") {
                    state.showExpanded = true
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Theme.elevated.opacity(0.55))
    }

    private func iconButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.text2)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var generatingBody: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Generating \(artifact.languageLabel) artifact…")
                .font(Theme.sans(10.5))
                .foregroundStyle(Theme.muted)
            Spacer(minLength: 6)
            Text("\(lineCount) lines")
                .font(Theme.mono(9))
                .foregroundStyle(Theme.muted2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 11)
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill")
                .font(.system(size: 7.5, weight: .medium))
                .foregroundStyle(Theme.muted2)
            Text("Network blocked · self-contained preview")
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
            Spacer(minLength: 6)
            Text("\(lineCount) lines · \(byteCount) B")
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
    }

    private var lineCount: Int {
        artifact.source.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    private var byteCount: Int {
        artifact.source.utf8.count
    }

    private func copySource() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(artifact.source, forType: .string)
        state.copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            state.copied = false
        }
    }
}

// MARK: - Expanded viewer

struct ArtifactExpandedView: View {
    let artifact: PlaygroundArtifact
    @Environment(\.dismiss) private var dismiss

    @StateObject private var state = ArtifactCardState()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            Group {
                switch state.mode {
                case .preview:
                    HTMLPreviewView(html: artifact.previewHTML, reloadToken: state.reloadToken)
                case .code:
                    ScrollView([.vertical, .horizontal]) {
                        Text(PlaygroundMarkdownView.highlighted(artifact.source))
                            .font(Theme.code(11))
                            .textSelection(.enabled)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Theme.deep)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, idealWidth: 1040, minHeight: 620, idealHeight: 760)
        .background(Theme.bg)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Theme.primary)
            Text(artifact.displayTitle)
                .font(Theme.sans(12.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            Chip(text: artifact.languageLabel, tone: .neutral)

            Spacer(minLength: 8)

            Picker("View", selection: $state.mode) {
                Text("Preview").tag(ArtifactViewMode.preview)
                Text("Code").tag(ArtifactViewMode.code)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .frame(width: 170)

            Button {
                state.reloadToken += 1
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Reload preview")

            Button {
                copySource()
            } label: {
                Label(state.copied ? "Copied" : "Copy", systemImage: state.copied ? "checkmark" : "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(state.copied ? "Copied" : "Copy source")

            Button {
                saveToFile()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .font(Theme.sans(10.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Save as .\(ArtifactExporter.fileExtension(for: artifact))")

            Button {
                openInBrowser()
            } label: {
                Label("Open in browser", systemImage: "safari")
                    .font(Theme.sans(10.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Export to a temporary file and open it in the default browser")

            Button {
                dismiss()
            } label: {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(.bar)
    }

    private func copySource() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(artifact.source, forType: .string)
        state.copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            state.copied = false
        }
    }

    private func saveToFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [ArtifactExporter.contentType(for: artifact)]
        panel.nameFieldStringValue = ArtifactExporter.fileName(for: artifact)
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? artifact.source.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func openInBrowser() {
        guard let url = ArtifactExporter.writeTemporary(artifact) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - View state

enum ArtifactViewMode: String {
    case preview, code
}

@MainActor
final class ArtifactCardState: ObservableObject {
    @Published var mode: ArtifactViewMode = .preview
    @Published var showExpanded = false
    @Published var copied = false
    @Published var reloadToken = 0
}
