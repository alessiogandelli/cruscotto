import SwiftUI

/// Plain chat workbench, separate from the Copilot diagnostics panel.
struct PlaygroundView: View {
    let store: Store
    @StateObject private var model = PlaygroundModel()

    private let suggestions = [
        "Write a haiku about the sea.",
        "Explain what a shell pipeline is in three sentences.",
        "Suggest a name for a small hardware project.",
    ]

    var body: some View {
        VStack(spacing: 0) {
            configuration
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 12)
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            conversation
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            composer
        }
        .background(Theme.bg)
        .onAppear { model.start(serverURL: store.serverURLString) }
        .onDisappear { model.stop() }
        .onChange(of: store.serverURLString) { _, value in model.start(serverURL: value) }
    }

    // MARK: - Model and parameters

    private var configuration: some View {
        Panel("Playground", subtitle: "Plain chat with any available provider. Nothing about this Mac is added to the conversation; diagnostics live in the Copilot panel.") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    labeledPicker("Provider") {
                        Picker("Provider", selection: Binding(
                            get: { model.selectedProviderID },
                            set: { model.selectProvider($0) }
                        )) {
                            ForEach(model.providers) { provider in
                                Text(provider.available == true ? provider.name : "\(provider.name) (offline)")
                                    .tag(provider.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(minWidth: 150)
                    }
                    labeledPicker("Model") {
                        Picker("Model", selection: Binding(
                            get: { model.selectedModel },
                            set: { model.selectModel($0) }
                        )) {
                            if model.currentModels.isEmpty {
                                Text("No models").tag("")
                            }
                            ForEach(model.currentModels, id: \.self) { id in
                                Text(id).tag(id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(minWidth: 260, maxWidth: 420)
                        .disabled(model.currentModels.isEmpty)
                    }
                    Spacer()
                    providerState
                    Button("Refresh") { model.refreshProviders(serverURL: store.serverURLString) }
                        .controlSize(.small)
                    Button("Clear") { model.clear() }
                        .controlSize(.small)
                        .disabled(model.messages.isEmpty && model.error == nil)
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("System prompt (optional)")
                            .font(Theme.sans(10, weight: .medium))
                            .foregroundStyle(Theme.muted2)
                        TextField("e.g. You are a concise technical assistant.", text: $model.systemPrompt, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(Theme.sans(11))
                            .lineLimit(1...3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Temperature · \(String(format: "%.1f", model.temperature))")
                            .font(Theme.sans(10, weight: .medium))
                            .foregroundStyle(Theme.muted2)
                            .fixedSize()
                        Slider(value: $model.temperature, in: 0...2, step: 0.1)
                            .frame(width: 140)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Max tokens")
                            .font(Theme.sans(10, weight: .medium))
                            .foregroundStyle(Theme.muted2)
                        Stepper(value: $model.maxTokens, in: 64...8192, step: 128) {
                            Text("\(model.maxTokens)")
                                .font(Theme.mono(11))
                                .foregroundStyle(Theme.text2)
                        }
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func labeledPicker<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.muted2)
            content()
        }
    }

    @ViewBuilder
    private var providerState: some View {
        if let error = model.providersError {
            Chip(text: "server offline", tone: .crit)
                .help(error)
        } else if model.providers.isEmpty {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Loading providers…")
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.muted)
            }
        } else if let provider = model.currentProvider {
            if provider.available == true {
                Chip(text: provider.local == true ? "local" : "remote", tone: .ok)
                    .help((provider.baseUrl ?? "") + " · \(provider.kind ?? "")")
            } else {
                Chip(text: "offline", tone: .crit)
                    .help(provider.error ?? "Provider unavailable")
            }
        }
    }

    // MARK: - Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.messages.isEmpty {
                        emptyState
                    }
                    ForEach(model.messages) { message in
                        PlaygroundMessageRow(
                            message: message,
                            streaming: model.streaming && message.id == model.messages.last?.id
                        )
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("playground-bottom")
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
            .onChange(of: model.messages.count) { _, _ in
                proxy.scrollTo("playground-bottom", anchor: .bottom)
            }
            .onChange(of: model.messages.last?.content) { _, _ in
                proxy.scrollTo("playground-bottom", anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plain chat")
                .font(Theme.sans(13, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Pick a provider and a model and talk to it directly. Unlike the Copilot, this Playground does not attach machine metrics, events or diagnostics — use the Copilot panel (sparkles button or menu) for questions about this Mac.")
                .font(Theme.sans(11))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button {
                        model.input = suggestion
                        model.send(serverURL: store.serverURLString)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8))
                                .foregroundStyle(Theme.muted2)
                            Text(suggestion)
                                .font(Theme.sans(10.5))
                                .foregroundStyle(Theme.text2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 9)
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

    // MARK: - Composer

    private var composer: some View {
        VStack(spacing: 6) {
            if let error = model.error ?? model.currentProvider?.error, !error.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.critical)
                    Text(error)
                        .font(Theme.sans(10))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message \(model.currentProvider?.name ?? "the model")…", text: $model.input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1...5)
                    .onSubmit { send() }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                Button {
                    if model.streaming {
                        model.cancelStreaming()
                    } else {
                        send()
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
                .disabled(!model.streaming && (model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.providerAvailable || model.selectedModel.isEmpty))
                .help(model.streaming ? "Stop generating" : "Send")
            }
            Text(composerNote)
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var composerNote: String {
        if model.streaming { return "Streaming from \(model.currentProvider?.name ?? "provider")…" }
        let provider = model.currentProvider?.name ?? "no provider"
        let modelName = model.selectedModel.isEmpty ? "no model" : model.selectedModel
        return "Plain chat · \(provider) · \(modelName) · no machine context attached"
    }

    private func send() {
        model.send(serverURL: store.serverURLString)
    }
}

private struct PlaygroundMessageRow: View {
    let message: PlaygroundMessage
    let streaming: Bool

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 80)
                Text(message.content)
                    .font(Theme.sans(12))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                            .lineLimit(8)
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
                            Text("Waiting for the model…")
                                .font(Theme.sans(10))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                } else {
                    MessageText(text: message.content)
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Theme.borderSoft, lineWidth: 1)
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
