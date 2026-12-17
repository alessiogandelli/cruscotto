import SwiftUI

struct OverviewView: View {
    let store: Store

    private var sample: Sample? { store.sample }
    private var series: HistorySeries { store.historyForRange ?? .empty }

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .padding(.bottom, 40)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HealthStrip(health: store.health)

            if let sample {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 178), spacing: 12)], spacing: 12) {
                    cpuKpi(sample)
                    memoryKpi(sample)
                    tempKpi(sample)
                    powerKpi(sample)
                    diskKpi(sample)
                    networkKpi(sample)
                }

                HStack(alignment: .top, spacing: 12) {
                    cpuPanel
                    memoryPanel
                }

                HStack(alignment: .top, spacing: 12) {
                    thermalPanel(sample)
                    networkPanel
                    diskPanel
                }

                HStack(alignment: .top, spacing: 12) {
                    topProcesses(sample.processes ?? [], kind: .cpu)
                    topProcesses(sample.ramProcesses ?? [], kind: .memory)
                    servicesPanel
                }
            } else {
                EmptyNote(text: "No samples yet. The collector writes one every few seconds.")
            }

            Text("Data sources: macmon, top, vm_stat, iostat, netstat, ps, launchctl, tailscale and the oMLX API. Sampled locally every \(store.now?.interval ?? 5) seconds and kept on disk for 24 hours. Values the machine cannot report are shown as —.")
                .font(Theme.sans(10.5))
                .foregroundStyle(Theme.muted2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    // MARK: - KPI cards

    private func cpuKpi(_ sample: Sample) -> some View {
        let cores = sample.cores ?? []
        let p = cores.filter { $0.tier == "P" }.count
        let e = cores.filter { $0.tier == "E" }.count
        let busy = sample.cpuBusy
        let tone: Tone = (busy ?? 0) >= 95 ? .crit : (busy ?? 0) >= 85 ? .warn : .neutral
        return KpiCard(
            label: "CPU",
            value: Fmt.number(busy, digits: 1),
            unit: busy == nil ? "" : "%",
            sub: Text("load \(Fmt.number(sample.load1, digits: 2)) · \(p)P + \(e)E cores"),
            tone: tone,
            spark: series.series("cpu_busy"),
            trend: series.delta("cpu_busy")
        )
    }

    private func memoryKpi(_ sample: Sample) -> some View {
        let parts = Fmt.bytesParts(sample.ramUsed)
        let pressure = pressureLabel(sample.pressureLevel)
        let tone: Tone = (sample.pressureLevel ?? 0) >= 1 || (sample.memPressure ?? 0) >= 85 ? .warn : .neutral
        return KpiCard(
            label: "Memory",
            value: parts.value,
            unit: parts.unit,
            sub: Text("\(Fmt.pct(sample.memPressure)) of \(Fmt.bytes(sample.memTotal)) · pressure \(pressure)"),
            tone: tone,
            spark: series.series("ram_used"),
            trend: series.delta("ram_used")
        )
    }

    private func tempKpi(_ sample: Sample) -> some View {
        let temp = sample.cpuTemp
        let tone: Tone = (temp ?? 0) >= 95 ? .crit : (temp ?? 0) >= 85 ? .warn : .neutral
        let fan: String
        if let rpm = sample.fanRpm {
            fan = "\(Fmt.integer(rpm)) / \(sample.fanMax.map { Fmt.integer($0) } ?? "—") rpm"
        } else {
            fan = "—"
        }
        return KpiCard(
            label: "Temperature",
            value: temp.map { Fmt.integer($0) } ?? "—",
            unit: temp == nil ? "" : "°C",
            sub: Text("GPU \(Fmt.temp(sample.gpuTemp)) · fan \(fan)"),
            tone: tone,
            spark: series.series("cpu_temp"),
            trend: series.delta("cpu_temp")
        )
    }

    private func powerKpi(_ sample: Sample) -> some View {
        KpiCard(
            label: "Power",
            value: Fmt.number(sample.powerWall, digits: 1),
            unit: sample.powerWall == nil ? "" : "W",
            sub: Text("CPU \(Fmt.watt(sample.powerCpu)) · GPU \(Fmt.watt(sample.powerGpu)) · RAM \(Fmt.watt(sample.powerRam))"),
            spark: series.series("power_wall"),
            trend: series.delta("power_wall")
        )
    }

    private func diskKpi(_ sample: Sample) -> some View {
        let usedPct: Double? = {
            guard let total = sample.diskTotal, total > 0, let used = sample.diskUsed else { return nil }
            return (used / total) * 100
        }()
        let freePct: Double? = {
            guard let total = sample.diskTotal, total > 0, let free = sample.diskFree else { return nil }
            return (free / total) * 100
        }()
        let tone: Tone = (freePct ?? 100) < 5 ? .crit : (freePct ?? 100) < 10 ? .warn : .neutral
        return KpiCard(
            label: "Disk",
            value: usedPct.map { Fmt.number($0, digits: 1) } ?? "—",
            unit: usedPct == nil ? "" : "% used",
            sub: Text("\(Fmt.bytes(sample.diskFree)) free of \(Fmt.bytes(sample.diskTotal))"),
            tone: tone,
            spark: series.series("disk_used"),
            trend: series.delta("disk_used")
        )
    }

    private func networkKpi(_ sample: Sample) -> some View {
        let down = sample.netInRate
        let up = sample.netOutRate
        let combined: Double? = (down == nil && up == nil) ? nil : (down ?? 0) + (up ?? 0)
        let parts = Fmt.rateParts(combined)
        return KpiCard(
            label: "Network",
            value: parts.value,
            unit: parts.unit,
            sub: Text("↓ \(Fmt.rate(down)) · ↑ \(Fmt.rate(up))"),
            spark: combinedSeries(["net_in_rate", "net_out_rate"]),
            trend: series.delta("net_in_rate")
        )
    }

    // MARK: - Panels

    private var cpuPanel: some View {
        Panel("CPU & load", subtitle: "Busy percentage over the selected window") {
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "CPU busy", key: "cpu_busy", color: Theme.primary, area: true),
                ],
                height: 180,
                yDomain: 0...100,
                yLabel: { "\(Int($0))%" }
            )
            SparkStatRow(
                label: "Load 1m",
                value: Fmt.number(series.latest("load1"), digits: 2),
                values: series.series("load1"),
                color: Theme.warning
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var memoryPanel: some View {
        Panel("Memory", subtitle: "RAM in use, swap and compressed pages") {
            ChartLegend(items: [
                ("RAM used", Theme.success),
                ("Swap used", Theme.warning),
                ("Compressed", Theme.purple),
            ])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "RAM used", key: "ram_used", color: Theme.success, area: true),
                    ChartLine(name: "Swap used", key: "swap_used", color: Theme.warning, width: 1.1),
                    ChartLine(name: "Compressed", key: "mem_compressed", color: Theme.purple, width: 1.0),
                ],
                height: 180,
                yLabel: { Fmt.axisBytes($0) }
            )
        }
        .frame(maxWidth: .infinity)
    }

    private func thermalPanel(_ sample: Sample) -> some View {
        Panel("Thermal & power", subtitle: "CPU / GPU temperature and wall power") {
            ChartLegend(items: [("CPU", Theme.critical), ("GPU", Theme.warning)])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "CPU", key: "cpu_temp", color: Theme.critical, area: true),
                    ChartLine(name: "GPU", key: "gpu_temp", color: Theme.warning),
                ],
                height: 150,
                yLabel: { "\(Int($0))°" }
            )
            SparkStatRow(
                label: "Power",
                value: Fmt.watt(series.latest("power_wall")),
                values: series.series("power_wall"),
                color: Theme.cyan
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var networkPanel: some View {
        Panel("Network", subtitle: "Physical interfaces, bytes per second") {
            ChartLegend(items: [("Down", Theme.primary), ("Up", Theme.pink)])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "Down", key: "net_in_rate", color: Theme.primary, area: true),
                    ChartLine(name: "Up", key: "net_out_rate", color: Theme.pink),
                ],
                height: 150,
                yLabel: { Fmt.axisBytes($0) + "/s" }
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var diskPanel: some View {
        Panel("Disk throughput", subtitle: "Read plus write, all disks") {
            ChartLegend(items: [("Disk I/O", Theme.cyan)])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "Disk I/O", key: "disk_io_mbs", color: Theme.cyan, area: true),
                ],
                height: 150,
                yLabel: { "\(Fmt.number($0, digits: 0)) MB/s" }
            )
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Lists

    private enum TopKind { case cpu, memory }

    private func topProcesses(_ processes: [ProcessEntry], kind: TopKind) -> some View {
        let rows = Array(processes.prefix(8))
        let maximum = max(rows.map { kind == .cpu ? ($0.cpuPct ?? 0) : ($0.bytes ?? 0) }.max() ?? 0, 1)
        return Panel(
            kind == .cpu ? "Top processes by CPU" : "Top processes by memory",
            subtitle: kind == .cpu ? "live CPU%" : "physical footprint / RSS"
        ) {
            if rows.isEmpty {
                EmptyNote(text: "No process data yet")
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let raw = kind == .cpu ? (row.cpuPct ?? 0) : (row.bytes ?? 0)
                        let fraction = raw / maximum
                        let color: Color = kind == .cpu && (row.cpuPct ?? 0) >= 80 ? Theme.warning : Theme.primary
                        MiniRow(
                            name: row.name,
                            bar: (fraction, color),
                            leading: { EmptyView() },
                            trailing: {
                                Text(kind == .cpu ? "\(Fmt.number(row.cpuPct, digits: 0))%" : Fmt.bytes(row.bytes))
                            }
                        )
                        .help("\(row.name) · PID \(row.pid) · \(row.user ?? "")")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var servicesPanel: some View {
        let order: [String: Int] = ["running": 0, "warning": 1, "error": 2, "stopped": 3]
        let list = (store.services?.services ?? [])
            .sorted { (order[$0.status] ?? 9) < (order[$1.status] ?? 9) }
            .prefix(8)
        return Panel("Services", subtitle: "launchd agents, brew services and tracked processes") {
            if list.isEmpty {
                EmptyNote(text: store.servicesError ?? "Service discovery unavailable")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list)) { service in
                        MiniRow(
                            name: service.name,
                            leading: { Dot(tone: statusTone(service.status)) },
                            trailing: {
                                Text(service.status == "running" ? Fmt.uptime(service.uptimeS) : service.status)
                            }
                        )
                        .help(service.detail ?? service.status)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers

    private func combinedSeries(_ keys: [String]) -> [Double?] {
        guard let end = series.ts.indices.last else { return [] }
        return series.ts.indices.map { index -> Double? in
            let values = keys.compactMap { key -> Double? in
                let array = series.series(key)
                guard index < array.count else { return nil }
                return array[index]
            }
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        .prefix(end + 1)
        .map { $0 }
    }

    private func pressureLabel(_ level: Int?) -> String {
        switch level {
        case 0: return "normal"
        case 1: return "warning"
        case 2: return "critical"
        default: return "unknown"
        }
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

struct SparkStatRow: View {
    let label: String
    let value: String
    let values: [Double?]
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted2)
            Text(value)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.text2)
            Sparkline(values: values, color: color)
                .frame(height: 18)
        }
    }
}
