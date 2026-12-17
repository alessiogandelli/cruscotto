import SwiftUI

struct RootView: View {
    let store: Store
    let actions: AppActions
    let copilot: CopilotViewModel
    let playground: PlaygroundModel

    private var content: some View {
        VStack(spacing: 0) {
            if let error = store.errorText, !store.connected {
                ErrorNote(title: "Server not reachable", message: error)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
            }
            if store.loading && store.now == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading system data…")
                        .font(Theme.sans(12))
                        .foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                switch store.selectedView {
                case .overview:
                    OverviewView(store: store)
                case .resources:
                    ResourcesView(store: store)
                case .processes:
                    ProcessesView(store: store)
                case .services:
                    ServicesView(store: store)
                case .ai:
                    AIView(store: store)
                case .infra:
                    InfrastructureView(store: store)
                case .playground:
                    PlaygroundView(store: store, model: playground)
                case .images:
                    ImagesView(store: store)
                case .history:
                    HistoryView(store: store)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(store: store)
                .frame(width: 224)
            Rectangle()
                .fill(Theme.borderSoft)
                .frame(width: 1)
            VStack(spacing: 0) {
                TopBarView(store: store)
                Rectangle()
                    .fill(Theme.borderSoft)
                    .frame(height: 1)
                content
            }
            .background(Theme.bg)
            if store.copilotOpen {
                Rectangle()
                    .fill(Theme.borderSoft)
                    .frame(width: 1)
                CopilotView(model: copilot, store: store)
                    .frame(width: 380)
            }
        }
        .background(Theme.bg)
        .frame(minWidth: 1080, minHeight: 700)
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    let store: Store

    private let monitor: [AppView] = [.overview, .ai, .resources, .processes, .infra, .services]
    private let tools: [AppView] = [.playground, .images]
    private let analysis: [AppView] = [.history]

    private var selection: Binding<AppView?> {
        Binding(
            get: { store.selectedView },
            set: { value in
                if let value { store.selectedView = value }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.elevated)
                    .overlay(
                        Image(systemName: "macmini")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.primary)
                    )
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Cruscotto")
                        .font(Theme.sans(13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(store.info?.displayName ?? "Mac mini")
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 56)

            Rectangle().fill(Theme.borderSoft).frame(height: 1)

            List(selection: selection) {
                Section("Monitor") {
                    ForEach(monitor) { view in
                        Label(view.title, systemImage: view.symbol)
                            .tag(view)
                    }
                }
                Section("AI Tools") {
                    ForEach(tools) { view in
                        Label(view.title, systemImage: view.symbol)
                            .tag(view)
                    }
                }
                Section("Analysis") {
                    ForEach(analysis) { view in
                        Label(view.title, systemImage: view.symbol)
                            .tag(view)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Dot(tone: store.connected ? .ok : .crit, live: true)
                    Text(store.connected ? "Sampler live" : "Sampler offline")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted)
                }
                Text("\(store.now?.interval ?? 5) s interval · local only")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.muted2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .background(.regularMaterial)
    }
}

// MARK: - Top bar

private struct TopBarView: View {
    let store: Store

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.selectedView.title)
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(store.selectedView.subtitle)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            if showsTimeRange {
                coverageNote
                RangeControl(store: store)
            }
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Dot(tone: store.connected ? .ok : (store.loading ? .warn : .crit))
                    Text(Fmt.clock(store.lastUpdate))
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.text2)
                }
                HStack(spacing: 5) {
                    Text("up")
                        .font(Theme.sans(11))
                        .foregroundStyle(Theme.muted2)
                    Text(Fmt.uptime(store.uptimeSeconds))
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.text2)
                }
            }
            .fixedSize()
            Button {
                store.copilotOpen.toggle()
            } label: {
                Label("Copilot", systemImage: "sparkles")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(store.copilotOpen ? Color.accentColor : nil)
            .help("Copilot")
            Button {
                store.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Refresh now (⌘R)")
        }
        .padding(.horizontal, 22)
        .frame(height: 56)
        .background(.bar)
    }

    /// The time-range selector belongs to monitoring and history; the AI Tools
    /// views (Playground, Images) have no time series, so it is hidden there.
    private var showsTimeRange: Bool {
        switch store.selectedView {
        case .playground, .images: return false
        default: return true
        }
    }

    @ViewBuilder
    private var coverageNote: some View {
        if store.isWindowLimited, let since = store.historySince {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text("since \(Fmt.hhmm(since))")
            }
            .font(Theme.sans(10.5))
            .foregroundStyle(Theme.muted2)
            .fixedSize()
            .help("The archive is shorter than the selected range. It grows as samples accumulate.")
        }
    }
}
