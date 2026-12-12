import SwiftUI

struct RootView: View {
    let store: Store
    let actions: AppActions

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
                        .font(Theme.sans(11.5))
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
                case .ai, .infra, .services, .history:
                    ComingSoonView(view: store.selectedView)
                        .padding(22)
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
        }
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1080, minHeight: 700)
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    let store: Store

    private let monitor: [AppView] = [.overview, .ai, .resources, .processes, .infra, .services]
    private let analysis: [AppView] = [.history]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.elevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .overlay(
                        Image(systemName: "macmini")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.primary)
                    )
                    .frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Control Center")
                        .font(Theme.sans(12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Mac mini".uppercased())
                        .font(Theme.sans(9))
                        .tracking(0.6)
                        .foregroundStyle(Theme.muted2)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 56)

            Rectangle().fill(Theme.borderSoft).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel(text: "Monitor")
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 5)
                    ForEach(monitor) { view in
                        NavRow(store: store, view: view)
                    }
                    SectionLabel(text: "Analysis")
                        .padding(.horizontal, 12)
                        .padding(.top, 14)
                        .padding(.bottom, 5)
                    ForEach(analysis) { view in
                        NavRow(store: store, view: view)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }

            Spacer(minLength: 0)

            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Dot(tone: store.connected ? .ok : .crit, live: true)
                    Text(store.connected ? "Sampler live" : "Sampler offline")
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.muted)
                }
                Text("\(store.now?.interval ?? 5) s interval · local only")
                    .font(Theme.mono(9.5))
                    .foregroundStyle(Theme.muted2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .background(Theme.deep)
    }
}

private struct NavRow: View {
    let store: Store
    let view: AppView

    private var selected: Bool { store.selectedView == view }

    var body: some View {
        Button {
            store.selectedView = view
        } label: {
            HStack(spacing: 9) {
                Image(systemName: view.symbol)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 17)
                    .foregroundStyle(selected ? Theme.primary : Theme.muted)
                Text(view.title)
                    .font(Theme.sans(11.5, weight: .medium))
                    .foregroundStyle(selected ? Theme.text : Theme.muted)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if view.phase > 1 {
                    Text("P\(view.phase)")
                        .font(Theme.mono(8.5))
                        .foregroundStyle(Theme.muted2)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Theme.elevated)
                        )
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Theme.elevated : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(selected ? Theme.border : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Top bar

private struct TopBarView: View {
    let store: Store

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.selectedView.title)
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(store.selectedView.subtitle)
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            RangeSelector(store: store)
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Dot(tone: store.connected ? .ok : (store.loading ? .warn : .crit))
                    Text(Fmt.clock(store.lastUpdate))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text2)
                }
                HStack(spacing: 5) {
                    Text("up")
                        .font(Theme.sans(10))
                        .foregroundStyle(Theme.muted2)
                    Text(Fmt.uptime(store.uptimeSeconds))
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text2)
                }
            }
            .fixedSize()
            Button {
                store.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Refresh now (⌘R)")
        }
        .padding(.horizontal, 22)
        .frame(height: 56)
        .background(Theme.bg)
    }
}

private struct RangeSelector: View {
    let store: Store

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TimeRange.all) { range in
                Button {
                    store.setRange(range.seconds)
                } label: {
                    Text(range.label)
                        .font(Theme.mono(9.5, weight: .medium))
                        .foregroundStyle(store.range == range.seconds ? Theme.text : Theme.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(store.range == range.seconds ? Theme.elevated : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(Fmt.rangeLabel(range.seconds))
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .fixedSize()
    }
}

// MARK: - Placeholder for later phases

struct ComingSoonView: View {
    let view: AppView

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: view.symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.primary)
                Text(view.title)
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Chip(text: "Phase \(view.phase)", tone: .neutral)
            }
            Text("This view is part of the native rewrite and arrives in phase \(view.phase). Until then the complete dashboard is available in the browser.")
                .font(Theme.sans(11.5))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
        )
    }
}
