import SwiftUI
import Combine

@MainActor
final class ServicesModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case running = "Running"
        case stopped = "Stopped"
        case problems = "Problems"

        var id: String { rawValue }
    }

    @Published var filter: Filter = .all
    @Published var query = ""
    @Published var selected: ServiceEntry?
}

struct ServicesView: View {
    let store: Store
    @StateObject private var model = ServicesModel()

    private var services: [ServiceEntry] {
        (store.services?.services ?? []).filter { service in
            switch model.filter {
            case .all: break
            case .running: if service.status != "running" { return false }
            case .stopped: if service.status != "stopped" { return false }
            case .problems: if service.status != "warning" && service.status != "error" { return false }
            }
            guard !model.query.isEmpty else { return true }
            let needle = model.query.lowercased()
            return service.name.lowercased().contains(needle)
                || service.id.lowercased().contains(needle)
                || (service.detail ?? "").lowercased().contains(needle)
        }
        .sorted { left, right in
            let order = ["warning": 0, "error": 1, "running": 2, "stopped": 3]
            let l = order[left.status] ?? 9
            let r = order[right.status] ?? 9
            if l != r { return l < r }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let error = store.servicesError {
                    ErrorNote(title: "Service discovery unavailable", message: error)
                }
                statStrip
                listPanel
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .sheet(item: $model.selected) { service in
            ServiceDetailSheet(service: service) { model.selected = nil }
        }
    }

    private var statStrip: some View {
        let all = store.services?.services ?? []
        let counts = store.services?.counts ?? [:]
        let running = counts["running"] ?? all.filter { $0.status == "running" }.count
        let stopped = counts["stopped"] ?? all.filter { $0.status == "stopped" }.count
        let problems = (counts["warning"] ?? 0) + (counts["error"] ?? 0)
        let launchd = all.filter { $0.source == "launchd" }.count
        let brew = all.filter { $0.source == "brew" }.count
        let tracked = all.filter { $0.source == "process" }.count
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            StatCell(label: "Detected", value: String(all.count),
                     sub: Text("\(launchd) launchd · \(brew) brew"))
            StatCell(label: "Running", value: String(running),
                     sub: Text("with a live PID or launchd state"))
            StatCell(label: "Stopped", value: String(stopped),
                     sub: Text("installed but not running"))
            StatCell(label: "Problems", value: String(problems),
                     sub: Text("warning or error states"))
            StatCell(label: "Tracked processes", value: String(tracked),
                     sub: Text("known local services"))
        }
    }

    private var listPanel: some View {
        Panel("Detected services",
              subtitle: "launchd user agents, Homebrew services and known processes") {
            HStack(spacing: 8) {
                ForEach(ServicesModel.Filter.allCases) { item in
                    Button {
                        model.filter = item
                    } label: {
                        Text(item.rawValue)
                            .font(Theme.sans(10.5, weight: model.filter == item ? .semibold : .regular))
                            .foregroundStyle(model.filter == item ? Theme.text : Theme.muted)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(model.filter == item ? Theme.elevated : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(model.filter == item ? Theme.border : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.muted2)
                    TextField("Filter", text: $model.query)
                        .textFieldStyle(.plain)
                        .font(Theme.sans(10.5))
                        .frame(width: 140)
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.deep)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
                )
                if let date = Fmt.date(store.services?.generatedAt) {
                    Text("discovered \(Fmt.clock(date))")
                        .font(Theme.mono(9))
                        .foregroundStyle(Theme.muted2)
                }
            }
            .padding(.top, 2)

            headerRow
            Divider().overlay(Theme.borderSoft)
            if store.services == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading services…").font(Theme.sans(10.5)).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 14)
            } else if services.isEmpty {
                EmptyNote(text: "No services match this filter.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(services) { service in
                        row(service)
                        Divider().overlay(Theme.borderSoft)
                    }
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            Text("Service").frame(width: 220, alignment: .leading)
            Text("Status").frame(width: 78, alignment: .leading)
            Text("Source").frame(width: 72, alignment: .leading)
            Text("Detail").frame(maxWidth: .infinity, alignment: .leading)
            Text("PID").frame(width: 54, alignment: .trailing)
            Text("CPU").frame(width: 50, alignment: .trailing)
            Text("Memory").frame(width: 76, alignment: .trailing)
            Text("Uptime").frame(width: 76, alignment: .trailing)
        }
        .font(Theme.sans(9, weight: .semibold))
        .tracking(0.6)
        .foregroundStyle(Theme.muted2)
        .textCase(.uppercase)
        .padding(.vertical, 5)
    }

    private func row(_ service: ServiceEntry) -> some View {
        Button {
            model.selected = service
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(service.name)
                        .font(Theme.sans(11.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(service.id)
                        .font(Theme.mono(9))
                        .foregroundStyle(Theme.muted2)
                        .lineLimit(1)
                }
                .frame(width: 220, alignment: .leading)

                HStack(spacing: 5) {
                    Circle().fill(statusTone(service.status).color).frame(width: 6, height: 6)
                    Text(service.status)
                        .font(Theme.sans(10.5))
                        .foregroundStyle(statusTone(service.status) == .muted ? Theme.muted : statusTone(service.status).color)
                }
                .frame(width: 78, alignment: .leading)

                Chip(text: service.source ?? "—")
                    .frame(width: 72, alignment: .leading)

                Text(service.detail ?? "—")
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(service.pid.map(String.init) ?? "—")
                    .font(Theme.mono(10)).foregroundStyle(Theme.text2)
                    .frame(width: 54, alignment: .trailing)
                Text(service.cpuPct.map { Fmt.pct($0) } ?? "—")
                    .font(Theme.mono(10)).foregroundStyle(Theme.text2)
                    .frame(width: 50, alignment: .trailing)
                Text(service.memBytes.map { Fmt.bytes($0) } ?? "—")
                    .font(Theme.mono(10)).foregroundStyle(Theme.text2)
                    .frame(width: 76, alignment: .trailing)
                Text(service.uptimeS.map { Fmt.uptime($0) } ?? "—")
                    .font(Theme.mono(10)).foregroundStyle(Theme.text2)
                    .frame(width: 76, alignment: .trailing)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusTone(_ status: String) -> Tone {
        switch status {
        case "running": return .ok
        case "warning": return .warn
        case "error": return .crit
        default: return .muted
        }
    }
}

private struct ServiceDetailSheet: View {
    let service: ServiceEntry
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.name)
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("\(service.id) · \(service.source ?? "process")")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted2)
                }
                Spacer()
                Button("Close") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }

            KeyValueGrid(rows: [
                ("Status", service.status),
                ("Source", service.source ?? "—"),
                ("Detail", service.detail ?? "—"),
                ("PID", service.pid.map(String.init) ?? "—"),
                ("CPU", service.cpuPct.map { Fmt.pct($0) } ?? "—"),
                ("Memory", service.memBytes.map { Fmt.bytes($0) } ?? "—"),
                ("Uptime", service.uptimeS.map { Fmt.uptime($0) } ?? "—"),
                ("Last change", Fmt.clock(Fmt.date(service.lastChangeTs))),
            ])

            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: 440, height: 300)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
    }
}
