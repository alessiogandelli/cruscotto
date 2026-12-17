import SwiftUI
import Combine

@MainActor
final class InfraViewModel: ObservableObject {
    @Published var storage: StorageResponse?
    @Published var network: NetworkResponse?
    @Published var traffic: TrafficResponse?
    @Published var storageError: String?
    @Published var networkError: String?
    @Published var trafficError: String?

    private var client: APIClient?
    private var task: Task<Void, Never>?
    private var serverURL: String?
    private var seconds = 1800

    func start(serverURL: String, seconds: Int) {
        if self.serverURL == serverURL, task != nil {
            updateRange(seconds)
            return
        }
        stop()
        self.serverURL = serverURL
        self.seconds = seconds
        guard let base = URL(string: serverURL) else {
            storageError = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        self.client = client
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.load(client: client)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }

    func updateRange(_ seconds: Int) {
        guard seconds != self.seconds else { return }
        self.seconds = seconds
        if let client {
            Task { await load(client: client) }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func load(client: APIClient) async {
        do {
            storage = try await client.get("api/storage", timeout: 15)
            storageError = nil
        } catch {
            storageError = error.localizedDescription
        }
        do {
            network = try await client.get("api/network", timeout: 20)
            networkError = nil
        } catch {
            networkError = error.localizedDescription
        }
        do {
            traffic = try await client.get(
                "api/traffic", query: ["seconds": String(seconds)], timeout: 25
            )
            trafficError = nil
        } catch {
            trafficError = error.localizedDescription
        }
    }
}

struct InfrastructureView: View {
    let store: Store
    @StateObject private var model = InfraViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                statStrip
                HStack(alignment: .top, spacing: 12) {
                    volumesPanel
                    interfacesPanel
                }
                tailscalePanel
                trafficPanel
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .onAppear { model.start(serverURL: store.serverURLString, seconds: store.range) }
        .onDisappear { model.stop() }
        .onChange(of: store.range) { _, value in model.updateRange(value) }
        .onChange(of: store.serverURLString) { _, value in
            model.start(serverURL: value, seconds: store.range)
        }
    }

    private var statStrip: some View {
        let storage = model.storage
        let network = model.network
        let usePct: Double? = {
            guard let total = storage?.diskTotal, total > 0, let used = storage?.diskUsed else { return nil }
            return used / total * 100
        }()
        let swapPct: Double? = {
            guard let total = storage?.swapTotal, total > 0, let used = storage?.swapUsed else { return nil }
            return used / total * 100
        }()
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            StatCell(label: "Disk used",
                     value: usePct.map { Fmt.pct($0) } ?? "—",
                     sub: Text(storage?.diskUsed.map { Fmt.bytes($0) } ?? "—"))
            StatCell(label: "Disk free",
                     value: Fmt.bytes(storage?.diskFree),
                     sub: Text(storage?.diskTotal.map { "of \(Fmt.bytes($0))" } ?? "—"))
            StatCell(label: "Disk I/O",
                     value: storage?.diskIoMbs.map { "\(Fmt.number($0, digits: 1)) MB/s" } ?? "—",
                     sub: Text("current throughput"))
            StatCell(label: "Swap",
                     value: swapPct.map { Fmt.pct($0) } ?? "—",
                     sub: Text(storage?.swapUsed.map { Fmt.bytes($0) } ?? "—"))
            StatCell(label: "TCP sockets",
                     value: network?.connections?.established.map(String.init) ?? "—",
                     sub: Text("\(network?.connections?.listening ?? 0) listening"))
            StatCell(label: "Tailscale peers",
                     value: network?.tailscale?.peersOnline.map(String.init) ?? "—",
                     sub: Text("of \(network?.tailscale?.peersTotal ?? 0) known"))
        }
    }

    private var volumesPanel: some View {
        Panel("Volumes", subtitle: "Mounted filesystems and space") {
            if let error = model.storageError {
                ErrorNote(title: "Storage unavailable", message: error)
            } else if let volumes = model.storage?.volumes, !volumes.isEmpty {
                VStack(spacing: 8) {
                    ForEach(volumes) { volume in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(volume.label ?? volume.mount)
                                    .font(Theme.sans(11, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                Text(volume.mount)
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                                    .lineLimit(1)
                                Spacer()
                                Text(Fmt.bytes(volume.used))
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.text2)
                                Text("/ \(Fmt.bytes(volume.total))")
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.muted2)
                            }
                            GaugeBar(fraction: (volume.percent ?? 0) / 100,
                                     tone: (volume.percent ?? 0) > 90 ? .crit : (volume.percent ?? 0) > 75 ? .warn : .ok)
                            HStack {
                                Text("free \(Fmt.bytes(volume.free))")
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                                Spacer()
                                Text(volume.percent.map { Fmt.pct($0) } ?? "—")
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                            }
                        }
                        if volume.id != volumes.last?.id {
                            Divider().overlay(Theme.borderSoft)
                        }
                    }
                }
            } else {
                EmptyNote(text: "No volumes reported.")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var interfacesPanel: some View {
        Panel("Interfaces", subtitle: "Where the machine is reachable") {
            if let error = model.networkError {
                ErrorNote(title: "Network unavailable", message: error)
            } else if let interfaces = model.network?.interfaces, !interfaces.isEmpty {
                VStack(spacing: 6) {
                    ForEach(interfaces) { interface in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(interface.status == "active" ? Theme.success : Theme.muted2)
                                .frame(width: 5, height: 5)
                            Text(interface.name)
                                .font(Theme.mono(10.5, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .frame(width: 44, alignment: .leading)
                            Text(interface.kind ?? "—")
                                .font(Theme.sans(10))
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(width: 92, alignment: .leading)
                            Text(interface.inet ?? interface.inet6 ?? "—")
                                .font(Theme.mono(9.5))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                            Spacer()
                            if interface.loopback == true {
                                Chip(text: "loopback")
                            } else {
                                Chip(text: interface.status ?? "—",
                                     tone: interface.status == "active" ? .ok : .muted)
                            }
                        }
                    }
                }
            } else {
                EmptyNote(text: "No interfaces reported.")
            }
        }
        .frame(width: 430)
    }

    private var tailscalePanel: some View {
        Panel("Tailscale", subtitle: "Tailnet state and peers") {
            if let state = model.network?.tailscale {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Chip(text: state.online == true ? "online" : (state.backendState ?? "unknown"),
                             tone: state.online == true ? .ok : .warn)
                        Text(state.ip ?? "—")
                            .font(Theme.mono(10.5))
                            .foregroundStyle(Theme.text2)
                        Text(state.dnsName ?? "—")
                            .font(Theme.mono(9.5))
                            .foregroundStyle(Theme.muted2)
                            .lineLimit(1)
                        Spacer()
                        Text("\(state.peersOnline ?? 0) of \(state.peersTotal ?? 0) peers online · relay \(state.relay ?? "—")")
                            .font(Theme.mono(10))
                            .foregroundStyle(Theme.muted2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    KeyValueGrid(rows: [
                        ("Tailnet", state.tailnet ?? "—"),
                        ("MagicDNS", state.magicDns ?? "—"),
                        ("Version", state.version ?? "—"),
                        ("Backend", state.backendState ?? "—"),
                    ])
                    if let peers = state.peers, !peers.isEmpty {
                        Divider().overlay(Theme.borderSoft)
                        VStack(spacing: 4) {
                            ForEach(peers) { peer in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(peer.online == true ? Theme.success : Theme.muted2)
                                        .frame(width: 5, height: 5)
                                    Text(peer.hostname ?? "—")
                                        .font(Theme.sans(10.5))
                                        .foregroundStyle(Theme.text2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(peer.os ?? "—")
                                        .font(Theme.sans(9.5))
                                        .foregroundStyle(Theme.muted2)
                                        .frame(width: 60, alignment: .leading)
                                    Text(peer.ip ?? "—")
                                        .font(Theme.mono(9.5))
                                        .foregroundStyle(Theme.muted2)
                                        .frame(width: 120, alignment: .trailing)
                                    if peer.active == true {
                                        Chip(text: "active", tone: .neutral)
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                EmptyNote(text: "Tailscale is not reporting state.")
            }
        }
    }

    private var trafficPanel: some View {
        Panel("Traffic", subtitle: "Per-destination TCP bytes from nettop") {
            if let error = model.trafficError {
                ErrorNote(title: "Traffic unavailable", message: error)
            } else if let traffic = model.traffic, traffic.available == true {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 16) {
                        trafficStat("In", traffic.totals?.inRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                        trafficStat("Out", traffic.totals?.outRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                        trafficStat("External in", traffic.totals?.externalInRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                        trafficStat("External out", traffic.totals?.externalOutRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                        trafficStat("Sockets", String(traffic.totals?.sockets ?? 0))
                        trafficStat("Destinations", String(traffic.totals?.destinations ?? 0))
                        trafficStat("Countries", String(traffic.countriesCount ?? 0))
                        Spacer()
                        if let series = traffic.series {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("IN").font(Theme.sans(8, weight: .semibold)).foregroundStyle(Theme.muted2)
                                Sparkline(values: series.inRate ?? [], color: Theme.primary).frame(width: 96, height: 20)
                            }
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("OUT").font(Theme.sans(8, weight: .semibold)).foregroundStyle(Theme.muted2)
                                Sparkline(values: series.outRate ?? [], color: Theme.success).frame(width: 96, height: 20)
                            }
                        }
                    }
                    Divider().overlay(Theme.borderSoft)
                    destinationHeader
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array((traffic.destinations ?? []).prefix(40))) { destination in
                                destinationRow(destination)
                                Divider().overlay(Theme.borderSoft)
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    if let fresh = traffic.newDestinations, !fresh.isEmpty {
                        Divider().overlay(Theme.borderSoft)
                        SectionLabel(text: "New destinations in this window")
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(Array(fresh.prefix(8))) { item in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(item.host ?? "—"):\(item.port ?? 0)")
                                        .font(Theme.mono(9.5))
                                        .foregroundStyle(Theme.text2)
                                    Text("\(item.process ?? "—") · \(item.scope ?? "—")")
                                        .font(Theme.sans(9))
                                        .foregroundStyle(Theme.muted2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            } else {
                EmptyNote(text: "Traffic counters are not available yet.")
            }
        }
    }

    private var destinationHeader: some View {
        HStack(spacing: 10) {
            Text("Destination").frame(maxWidth: .infinity, alignment: .leading)
            Text("Scope").frame(width: 64, alignment: .leading)
            Text("Owner").frame(width: 170, alignment: .leading)
            Text("Process").frame(width: 150, alignment: .leading)
            Text("In").frame(width: 78, alignment: .trailing)
            Text("Out").frame(width: 78, alignment: .trailing)
            Text("Total").frame(width: 78, alignment: .trailing)
        }
        .font(Theme.sans(10.5, weight: .medium))
        .foregroundStyle(Theme.muted2)
        .padding(.vertical, 5)
    }

    private func destinationRow(_ destination: TrafficDestination) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(destination.host):\(destination.port ?? 0)")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                if let service = destination.service {
                    Text(service)
                        .font(Theme.sans(9))
                        .foregroundStyle(Theme.muted2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Chip(text: destination.scope ?? "—", tone: scopeTone(destination.scope))
                .frame(width: 64, alignment: .leading)
            Text(ownerText(destination.net))
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)
            Text(destination.processes?.joined(separator: ", ") ?? "—")
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted2)
                .lineLimit(1)
                .frame(width: 150, alignment: .leading)
            Text(destination.inRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                .font(Theme.mono(9)).foregroundStyle(Theme.text2)
                .frame(width: 78, alignment: .trailing)
            Text(destination.outRate.map { Fmt.bytes($0) + "/s" } ?? "—")
                .font(Theme.mono(9)).foregroundStyle(Theme.text2)
                .frame(width: 78, alignment: .trailing)
            Text(Fmt.bytes((destination.bytesIn ?? 0) + (destination.bytesOut ?? 0)))
                .font(Theme.mono(9)).foregroundStyle(Theme.text2)
                .frame(width: 78, alignment: .trailing)
        }
        .padding(.vertical, 5)
    }

    private func ownerText(_ net: NetOwner?) -> String {
        guard let net else { return "—" }
        let org = net.org ?? net.orgRaw ?? net.ptr ?? "—"
        let country = net.country ?? ""
        return country.isEmpty ? org : "\(org) · \(country)"
    }

    private func scopeTone(_ scope: String?) -> Tone {
        switch scope {
        case "local": return .muted
        case "tailnet": return .neutral
        case "private": return .warn
        case "internet": return .ok
        default: return .muted
        }
    }

    private func trafficStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.sans(10, weight: .medium))
                .foregroundStyle(Theme.muted2)
            Text(value)
                .font(Theme.mono(12, weight: .semibold))
                .foregroundStyle(Theme.text)
        }
    }
}
