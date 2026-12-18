import SwiftUI

/// Plain chat workbench: provider/model toolbar, centered conversation,
/// composer with Enter-to-send and a collapsible settings popover. Separate
/// from the Copilot diagnostics panel and from the Images tool.
struct PlaygroundView: View {
    let store: Store
    @ObservedObject var model: PlaygroundModel

    private struct Suggestion {
        let text: String
        let artifact: Bool
    }

    private let suggestions = [
        Suggestion(text: "Create an HTML artifact: a Pomodoro timer.", artifact: true),
        Suggestion(text: "Create an HTML artifact: a landing page for a small coffee shop.", artifact: true),
        Suggestion(text: "Write a haiku about the sea.", artifact: false),
        Suggestion(text: "Explain what a shell pipeline is in three sentences.", artifact: false),
        Suggestion(text: "Suggest a name for a small hardware project.", artifact: false),
        Suggestion(text: "Summarize the difference between TCP and UDP in a table.", artifact: false),
    ]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            HStack(spacing: 0) {
                if model.showHistory {
                    historyPanel
                        .frame(width: 224)
                    Rectangle().fill(Theme.borderSoft).frame(width: 1)
                }
                VStack(spacing: 0) {
                    conversation
                    Rectangle().fill(Theme.borderSoft).frame(height: 1)
                    composer
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg)
        .onAppear { model.start(serverURL: store.serverURLString) }
        .onDisappear { model.stopPolling() }
        .onChange(of: store.serverURLString) { _, value in model.start(serverURL: value) }
        .sheet(isPresented: Binding(
            get: { model.showModelManager },
            set: { model.showModelManager = $0 }
        )) {
            ModelManagerView(
                store: store,
                initialProviderID: model.selectedProviderID,
                initialModelID: model.selectedModel,
                onUse: { provider, modelID in
                    model.use(providerID: provider, modelID: modelID)
                    model.showModelManager = false
                },
                onClose: { model.showModelManager = false }
            )
        }
        .alert("Rename conversation", isPresented: Binding(
            get: { model.renamingID != nil },
            set: { if !$0 { model.renamingID = nil } }
        )) {
            TextField("Title", text: Binding(
                get: { model.renameText },
                set: { model.renameText = $0 }
            ))
            Button("Rename") { model.commitRename() }
            Button("Cancel", role: .cancel) { model.renamingID = nil }
        }
        .confirmationDialog(
            "Delete this conversation?",
            isPresented: Binding(
                get: { model.deletingID != nil },
                set: { if !$0 { model.deletingID = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let id = model.deletingID {
                Button("Delete conversation", role: .destructive) { model.deleteConversation(id) }
            }
            Button("Cancel", role: .cancel) { model.deletingID = nil }
        } message: {
            Text("It is removed from this Mac's saved Playground history.")
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                model.showHistory.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help(model.showHistory ? "Hide conversations" : "Show conversations")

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
            .frame(width: 132)
            .disabled(model.providers.isEmpty)
            .help("Chat provider")

            Picker("Model", selection: Binding(
                get: { model.selectedModel },
                set: { model.selectModel($0) }
            )) {
                if model.currentModels.isEmpty {
                    Text("No models").tag("")
                }
                ForEach(model.currentModels) { detail in
                    Text(detail.id).tag(detail.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 190, maxWidth: 330)
            .disabled(model.currentModels.isEmpty)
            .help("Model")

            if let detail = model.currentModel {
                modelStatusChip(detail)
            }
            if let provider = model.currentProvider, provider.available == false,
               let message = provider.error, !message.isEmpty {
                Chip(text: "provider offline", tone: .crit)
                    .help(message)
            }

            Spacer(minLength: 8)

            Button {
                model.showSettings.toggle()
            } label: {
                Label("Settings", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(model.showSettings ? Color.accentColor : nil)
            .help("Advanced settings (system prompt, temperature, max tokens)")
            .popover(isPresented: Binding(
                get: { model.showSettings },
                set: { model.showSettings = $0 }
            ), arrowEdge: .bottom) {
                settingsPopover
            }

            Button {
                model.showModelManager = true
            } label: {
                Label("Models", systemImage: "square.stack.3d.up")
                    .font(Theme.sans(11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Manage models: loading, memory impact, unload")

            Button {
                model.refresh(serverURL: store.serverURLString)
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh providers and models")
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(.bar)
    }

    @ViewBuilder
    private func modelStatusChip(_ detail: CatalogModel) -> some View {
        if detail.isLoading == true {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("loading")
                    .font(Theme.sans(10.5, weight: .medium))
                    .foregroundStyle(Theme.warning)
            }
            .help("Model is loading into memory")
        } else if detail.loaded == true {
            Chip(text: "loaded", tone: .ok)
                .help("Resident in memory")
        } else {
            Chip(text: "not loaded", tone: .muted)
                .help("Loaded automatically on the first message, or from Models")
        }
    }

    private var settingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Advanced settings")
                    .font(Theme.sans(12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("These apply to the Playground only and are never sent to the Copilot.")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("System prompt (optional)")
                    .font(Theme.sans(10, weight: .medium))
                    .foregroundStyle(Theme.muted2)
                TextField("e.g. You are a concise technical assistant.", text: Binding(
                    get: { model.systemPrompt },
                    set: { model.systemPrompt = $0 }
                ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(Theme.sans(11))
                .lineLimit(2...5)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Temperature")
                        .font(Theme.sans(10, weight: .medium))
                        .foregroundStyle(Theme.muted2)
                    Spacer()
                    Text(String(format: "%.1f", model.temperature))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.text2)
                }
                Slider(value: Binding(
                    get: { model.temperature },
                    set: { model.temperature = $0 }
                ), in: 0...2, step: 0.1)
            }
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Maximum tokens")
                        .font(Theme.sans(10, weight: .medium))
                        .foregroundStyle(Theme.muted2)
                    Text("Upper bound for the answer")
                        .font(Theme.sans(9))
                        .foregroundStyle(Theme.muted2)
                }
                Spacer()
                Stepper(value: Binding(
                    get: { model.maxTokens },
                    set: { model.maxTokens = $0 }
                ), in: 64...8192, step: 128) {
                    Text("\(model.maxTokens)")
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.text2)
                        .frame(width: 44, alignment: .trailing)
                }
                .fixedSize()
            }
            if model.currentProvider?.kind == "omlx" {
                Toggle(isOn: Binding(
                    get: { model.thinking },
                    set: { model.thinking = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Think before answering")
                            .font(Theme.sans(11))
                            .foregroundStyle(Theme.text)
                        Text("Only oMLX; slower on this machine. Thinking tokens stay separate from the answer.")
                            .font(Theme.sans(9))
                            .foregroundStyle(Theme.muted2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.purple)
            }
            Divider().overlay(Theme.borderSoft)
            HStack {
                Button("Reset defaults") {
                    model.systemPrompt = ""
                    model.temperature = 0.7
                    model.maxTokens = 1024
                    model.thinking = false
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                Spacer()
                Button("Done") { model.showSettings = false }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 330)
        .background(Theme.bg)
    }

    // MARK: - History panel

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Conversations")
                    .font(Theme.sans(11.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button {
                    model.newConversation()
                } label: {
                    Label("New conversation", systemImage: "square.and.pencil")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("New conversation")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            Rectangle().fill(Theme.borderSoft).frame(height: 1)

            if model.conversations.isEmpty {
                EmptyNote(text: "No saved conversations.")
                    .padding(12)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(model.conversations.sorted(by: { $0.updatedAt > $1.updatedAt })) { conversation in
                            historyRow(conversation)
                        }
                    }
                    .padding(8)
                }
            }
            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            Text("Saved on this Mac · \(model.conversations.count) total")
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
                .padding(.horizontal, 12)
                .frame(height: 28)
        }
        .background(.regularMaterial)
    }

    private func historyRow(_ conversation: PlaygroundConversation) -> some View {
        let active = conversation.id == model.activeConversationID
        return Button {
            model.selectConversation(conversation.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title)
                    .font(Theme.sans(11, weight: active ? .semibold : .regular))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("\(conversation.messages.count) msg")
                    if !conversation.modelID.isEmpty {
                        Text("· \(conversation.modelID)")
                            .lineLimit(1)
                    }
                }
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? Theme.primary.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(active ? Theme.primary.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Rename…") { model.beginRename(conversation.id) }
            Button("Delete", role: .destructive) { model.deletingID = conversation.id }
        }
        .help("Right-click to rename or delete")
    }

    // MARK: - Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = model.providersError {
                        ErrorNote(title: "Provider list unavailable", message: error)
                    }
                    if model.messages.isEmpty {
                        emptyState
                    }
                    ForEach(model.messages) { message in
                        PlaygroundMessageRow(
                            message: message,
                            streaming: model.streaming && message.id == model.messages.last?.id,
                            streamStartedAt: model.streamStartedAt,
                            streamedChunks: model.streamedChunks
                        )
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("playground-bottom")
                }
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            .onChange(of: model.messages.count) { _, _ in
                proxy.scrollTo("playground-bottom", anchor: .bottom)
            }
            .onChange(of: model.messages.last?.content) { _, _ in
                proxy.scrollTo("playground-bottom", anchor: .bottom)
            }
            .onChange(of: model.activeConversationID) { _, _ in
                proxy.scrollTo("playground-bottom", anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.elevated)
                    .overlay(
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.primary)
                    )
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Plain chat")
                        .font(Theme.sans(16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Talk to \(model.currentProvider?.name ?? "a provider") directly. This is not the Copilot: no machine metrics or diagnostics are attached.")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                    Button {
                        if suggestion.artifact { model.artifactMode = true }
                        model.input = suggestion.text
                        model.send(serverURL: store.serverURLString)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: suggestion.artifact
                                  ? "chevron.left.forwardslash.chevron.right"
                                  : "arrow.up.right")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(suggestion.artifact ? Theme.primary : Theme.muted2)
                            Text(suggestion.text)
                                .font(Theme.sans(11))
                                .foregroundStyle(Theme.text2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.borderSoft, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.providerAvailable || model.selectedModel.isEmpty)
                }
            }
        }
        .padding(.top, 18)
    }

    // MARK: - Composer

    private var composer: some View {
        let providerError = model.currentProvider?.available == false ? model.currentProvider?.error : nil
        let errorText = model.error ?? providerError
        let canSend = !model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.providerAvailable && !model.selectedModel.isEmpty
        return VStack(spacing: 6) {
            if let errorText, !errorText.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.critical)
                    Text(errorText)
                        .font(Theme.sans(10))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 820, alignment: .leading)
            }
            VStack(spacing: 0) {
                ComposerTextView(
                    text: Binding(get: { model.input }, set: { model.input = $0 }),
                    height: Binding(get: { model.composerHeight }, set: { model.composerHeight = $0 }),
                    placeholder: "Message \(model.currentProvider?.name ?? "the model")…",
                    onSubmit: { send() },
                    minHeight: 46,
                    maxHeight: 170
                )
                .frame(height: model.composerHeight)
                .padding(.horizontal, 10)
                .padding(.top, 4)

                HStack(spacing: 8) {
                    Button {
                        model.artifactMode.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left.forwardslash.chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                            Text("HTML artifact")
                                .font(Theme.sans(9.5, weight: .medium))
                        }
                        .foregroundStyle(model.artifactMode ? Theme.primary : Theme.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(model.artifactMode ? Theme.primary.opacity(0.18) : Color.clear)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                model.artifactMode ? Theme.primary.opacity(0.5) : Theme.borderSoft,
                                lineWidth: 1
                            )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.streaming)
                    .help("Ask for a self-contained HTML artifact, previewed inline in the answer")
                    Text(model.artifactMode
                         ? "Next reply will be a self-contained HTML artifact"
                         : "Enter to send · Shift+Enter newline")
                        .font(Theme.mono(8.5))
                        .foregroundStyle(model.artifactMode ? Theme.primary.opacity(0.85) : Theme.muted2)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(composerModelLabel)
                        .font(Theme.mono(9))
                        .foregroundStyle(Theme.muted2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        if model.streaming {
                            model.cancelStreaming()
                        } else {
                            send()
                        }
                    } label: {
                        Label(model.streaming ? "Stop" : "Send",
                              systemImage: model.streaming ? "stop.fill" : "arrow.up")
                            .font(Theme.sans(10.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(model.streaming ? Theme.critical : Color.accentColor)
                    .disabled(!model.streaming && !canSend)
                    .help(model.streaming ? "Stop generating" : "Send (Enter)")
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 7)
                .padding(.top, 3)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
            .frame(maxWidth: 820)
            Text(model.streaming
                 ? "Streaming from \(model.currentProvider?.name ?? "provider")… plain chat, no machine context attached."
                 : "Plain chat · no machine context attached. Diagnostics stay in the Copilot panel.")
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted2)
                .frame(maxWidth: 820, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var composerModelLabel: String {
        let provider = model.currentProvider?.name ?? "no provider"
        let modelName = model.selectedModel.isEmpty ? "no model" : model.selectedModel
        return "\(provider) · \(modelName)"
    }

    private func send() {
        guard !model.streaming else { return }
        model.send(serverURL: store.serverURLString)
    }
}

private struct PlaygroundMessageRow: View {
    let message: PlaygroundMessage
    let streaming: Bool
    let streamStartedAt: Date?
    let streamedChunks: Int

    var body: some View {
        if message.role == "user" {
            HStack(alignment: .top) {
                Spacer(minLength: 80)
                Text(message.content)
                    .font(Theme.sans(12.5))
                    .foregroundStyle(Theme.text)
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.primary.opacity(0.16))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.primary.opacity(0.22), lineWidth: 1)
                    )
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                if !message.reasoning.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Reasoning")
                            .font(Theme.sans(10, weight: .medium))
                            .foregroundStyle(Theme.muted2)
                        Text(message.reasoning)
                            .font(Theme.code(10))
                            .foregroundStyle(Theme.muted2)
                            .lineLimit(8)
                            .textSelection(.enabled)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.deep)
                    )
                }
                if message.content.isEmpty {
                    if streaming {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Waiting for the model…")
                                .font(Theme.sans(10.5))
                                .foregroundStyle(Theme.muted)
                        }
                        .padding(.vertical, 3)
                    } else if message.failed {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.critical)
                            Text("No response — see the error below the conversation.")
                                .font(Theme.sans(10.5))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                } else {
                    PlaygroundMarkdownView(
                        text: message.content,
                        enableArtifacts: true,
                        artifactIDPrefix: message.id.uuidString
                    )
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(message.failed ? Theme.critical.opacity(0.4) : Theme.borderSoft, lineWidth: 1)
                        )
                }
                if streaming {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        let elapsed = streamStartedAt.map { max(context.date.timeIntervalSince($0), 0) } ?? 0
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Generating… \(String(format: "%.1f", elapsed)) s")
                                .font(Theme.mono(9.5))
                                .foregroundStyle(Theme.muted)
                            if streamedChunks > 0 {
                                Text("· ~\(streamedChunks) tokens")
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.muted2)
                            }
                        }
                    }
                } else if let duration = message.durationSeconds {
                    HStack(spacing: 8) {
                        Text(String(format: "%.1f s", duration))
                        if let tokens = message.completionTokens {
                            Text("· \(tokens) tokens")
                        }
                        if let tps = message.tokensPerSecond {
                            Text(String(format: "· %.1f tok/s", tps))
                        }
                    }
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted2)
                    .padding(.leading, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
