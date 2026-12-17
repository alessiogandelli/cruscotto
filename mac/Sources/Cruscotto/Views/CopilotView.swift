import SwiftUI

struct CopilotView: View {
    @ObservedObject var model: CopilotViewModel
    let store: Store

    private let suggestions = [
        "What is using the most memory right now?",
        "Is the machine under thermal pressure?",
        "Explain the network traffic in this window.",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            modeRow
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            conversation
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            composer
        }
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.primary)
            VStack(alignment: .leading, spacing: 0) {
                Text("Copilot · machine diagnostics")
                    .font(Theme.sans(12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("oMLX · reads live machine context")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
            }
            Spacer()
            Button {
                model.clear()
            } label: {
                Label("New conversation", systemImage: "trash")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("New conversation")
            Button {
                store.copilotOpen = false
            } label: {
                Label("Close Copilot", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("Close Copilot")
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
    }

    private var modeRow: some View {
        HStack(spacing: 10) {
            SegmentedControl(
                labels: CopilotMode.allCases.map(\.label),
                selection: Binding(
                    get: { CopilotMode.allCases.firstIndex(of: model.mode) ?? 0 },
                    set: { index in
                        guard CopilotMode.allCases.indices.contains(index) else { return }
                        model.mode = CopilotMode.allCases[index]
                    }
                ),
                accessibilityLabel: "Copilot mode"
            )
            .fixedSize()
            Spacer()
            Toggle(isOn: $model.thinking) {
                Label("Think", systemImage: "brain")
                    .font(Theme.sans(10.5))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(Theme.purple)
            .fixedSize()
            .help("Let the model reason first; slower on this machine")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.messages.isEmpty {
                        emptyState
                    }
                    ForEach(model.messages) { message in
                        MessageRow(message: message, streaming: model.streaming && message.id == model.messages.last?.id)
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .onChange(of: model.messages.count) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: model.messages.last?.content) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Ask about the machine")
                .font(Theme.sans(11.5, weight: .medium))
                .foregroundStyle(Theme.text)
            Text("The server builds the context from live metrics; the conversation never leaves this app.")
                .font(Theme.sans(10))
                .foregroundStyle(Theme.muted2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button {
                        model.input = suggestion
                        model.send(serverURL: store.serverURLString, rangeSeconds: store.range)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8))
                                .foregroundStyle(Theme.muted2)
                            Text(suggestion)
                                .font(Theme.sans(10))
                                .foregroundStyle(Theme.text2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Theme.borderSoft, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = model.error {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.critical)
                    Text(error)
                        .font(Theme.sans(9.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 7) {
                TextField(model.mode.placeholder, text: $model.input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1...4)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                Button {
                    if model.streaming {
                        model.stop()
                    } else {
                        model.send(serverURL: store.serverURLString, rangeSeconds: store.range)
                    }
                } label: {
                    Label(model.streaming ? "Stop" : "Send",
                          systemImage: model.streaming ? "stop.fill" : "arrow.up")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .tint(model.streaming ? Theme.critical : Color.accentColor)
                .disabled(!model.streaming && model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(model.streaming ? "Stop generating" : "Send")
            }
            Text(model.streaming ? "Streaming from the local model…" : "Uses live machine context. Plain chat is in Playground.")
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct MessageRow: View {
    let message: CopilotViewModel.Message
    let streaming: Bool

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 30)
                Text(message.content)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Theme.primary.opacity(0.15))
                    )
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !message.reasoning.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reasoning")
                            .font(Theme.sans(10, weight: .medium))
                            .foregroundStyle(Theme.muted2)
                        Text(message.reasoning)
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.muted2)
                            .lineLimit(6)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.deep)
                    )
                }
                if message.content.isEmpty {
                    if streaming && message.reasoning.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Thinking…")
                                .font(Theme.sans(10))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                } else {
                    MessageText(text: message.content)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Theme.borderSoft, lineWidth: 1)
                        )
                }
            }
        }
    }
}

struct MessageText: View {
    let text: String

    private enum Block {
        case prose(String)
        case code(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let portion):
                    Text(Self.attributed(portion))
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Theme.text2)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.deep)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Theme.borderSoft, lineWidth: 1)
                    )
                }
            }
        }
    }

    private static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var current: [String] = []
        var inCode = false
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    out.append(.code(current.joined(separator: "\n")))
                    current = []
                    inCode = false
                } else {
                    if !current.isEmpty {
                        out.append(.prose(current.joined(separator: "\n")))
                        current = []
                    }
                    inCode = true
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            out.append(inCode ? .code(current.joined(separator: "\n")) : .prose(current.joined(separator: "\n")))
        }
        return out.isEmpty ? [.prose(text)] : out
    }

    private static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
