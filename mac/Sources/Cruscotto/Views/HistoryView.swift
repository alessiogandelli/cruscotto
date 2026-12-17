import SwiftUI
import Combine

@MainActor
final class HistoryViewModel: ObservableObject {
    @Published var diagnostics: DiagnosticsResponse?
    @Published var error: String?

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
            error = "The server address is not valid."
            return
        }
        let client = APIClient(baseURL: base)
        self.client = client
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.load(client: client)
                try? await Task.sleep(nanoseconds: 10_000_000_000)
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
            diagnostics = try await client.get(
                "api/diagnostics", query: ["seconds": String(seconds)], timeout: 30
            )
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct HistoryView: View {
    let store: Store
    @StateObject private var model = HistoryViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let error = model.error {
                    ErrorNote(title: "Diagnostics unavailable", message: error)
                }
                if let data = model.diagnostics {
                    statStrip(data)
                    peaksPanel(data)
                    eventsPanel(data)
                } else if model.error == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the history window…")
                            .font(Theme.sans(11.5))
                            .foregroundStyle(Theme.muted)
                    }
                    .padding(.top, 8)
                }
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

    private func statStrip(_ data: DiagnosticsResponse) -> some View {
        let start = Fmt.date(data.start)
        let end = Fmt.date(data.end)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
            StatCell(label: "Samples", value: String(data.samples ?? 0),
                     sub: Text("in the selected window"))
            StatCell(label: "Window",
                     value: TimeRange.title(for: data.seconds ?? store.range),
                     sub: Text("\(Fmt.clock(start)) – \(Fmt.clock(end))"))
            StatCell(label: "Peaks", value: String(data.peaks.count),
                     sub: Text("maxima and minima worth a look"))
            StatCell(label: "Events", value: String(data.events.count),
                     sub: Text("thresholds and state changes"))
        }
    }

    private func peaksPanel(_ data: DiagnosticsResponse) -> some View {
        Panel("Peaks", subtitle: "The extremes in this window, with the processes at their peak") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
                ForEach(data.peaks) { peak in
                    peakCard(peak)
                }
            }
        }
    }

    private func peakCard(_ peak: DiagnosticPeak) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(peak.label)
                    .font(Theme.sans(11, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer()
                Chip(text: peak.kind ?? "—", tone: .muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatValue(peak.value, unit: peak.unit))
                    .font(Theme.mono(20, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(Fmt.clock(Fmt.date(peak.ts)))
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted2)
            }
            if let processes = peak.processes?.cpu ?? peak.processes?.mem, !processes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(processes.prefix(3))) { process in
                        HStack(spacing: 6) {
                            Text(process.name ?? "—")
                                .font(Theme.mono(9.5))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                            Spacer()
                            if let cpu = process.cpuPct {
                                Text(Fmt.pct(cpu))
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                            }
                            if let bytes = process.bytes {
                                Text(Fmt.bytes(bytes))
                                    .font(Theme.mono(9))
                                    .foregroundStyle(Theme.muted2)
                            }
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.deep)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }

    private func eventsPanel(_ data: DiagnosticsResponse) -> some View {
        Panel("Events", subtitle: "What changed and when") {
            if data.events.isEmpty {
                EmptyNote(text: "No events in this window.")
            } else {
                VStack(spacing: 0) {
                    ForEach(data.events.sorted { ($0.ts ?? 0) > ($1.ts ?? 0) }) { event in
                        HStack(alignment: .top, spacing: 8) {
                            Circle()
                                .fill(eventTone(event.severity).color)
                                .frame(width: 5, height: 5)
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(event.title ?? "—")
                                        .font(Theme.sans(11, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                    Chip(text: event.kind ?? "—")
                                    if let severity = event.severity, severity != "info" {
                                        Chip(text: severity, tone: eventTone(severity))
                                    }
                                }
                                if let detail = event.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(Theme.sans(10))
                                        .foregroundStyle(Theme.muted)
                                }
                            }
                            Spacer()
                            Text(Fmt.clock(Fmt.date(event.ts)))
                                .font(Theme.mono(9))
                                .foregroundStyle(Theme.muted2)
                        }
                        .padding(.vertical, 5)
                        Divider().overlay(Theme.borderSoft)
                    }
                }
            }
        }
    }

    private func formatValue(_ value: Double?, unit: String?) -> String {
        guard let value else { return "—" }
        switch unit ?? "" {
        case "%": return Fmt.pct(value)
        case "bytes": return Fmt.bytes(value)
        case "°C": return Fmt.temp(value)
        case "W": return Fmt.watt(value)
        case "MB/s": return "\(Fmt.number(value, digits: 1)) MB/s"
        case "B/s": return "\(Fmt.bytes(value))/s"
        default: return Fmt.number(value, digits: 1)
        }
    }

    private func eventTone(_ severity: String?) -> Tone {
        switch severity {
        case "ok": return .ok
        case "warning", "warn": return .warn
        case "error", "critical", "crit": return .crit
        default: return .neutral
        }
    }
}
