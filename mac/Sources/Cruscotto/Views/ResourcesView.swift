import SwiftUI

struct ResourcesView: View {
    let store: Store

    private var sample: Sample? { store.sample }
    private var series: HistorySeries { store.historyForRange ?? .empty }

    private let categoryColors: [String: Color] = [
        "modello": Theme.pink,
        "agenti": Theme.primary,
        "sistema": Theme.warning,
        "app": Theme.success,
        "other": Theme.gray,
        "unattributed": Theme.gray2,
    ]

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
            if let sample {
                statStrip(sample)

                HStack(alignment: .top, spacing: 12) {
                    coresPanel(sample)
                    cpuPanel
                }

                HStack(alignment: .top, spacing: 12) {
                    compositionPanel(sample)
                    memoryByWorkload
                }

                HStack(alignment: .top, spacing: 12) {
                    gpuPanel(sample)
                    thermalPanel
                    powerPanel
                }
            } else {
                EmptyNote(text: "No samples yet.")
            }
        }
    }

    // MARK: - Stat strip

    private func statStrip(_ sample: Sample) -> some View {
        let swapPct: Double? = {
            guard let total = sample.swapTotal, total > 0, let used = sample.swapUsed else { return nil }
            return (used / total) * 100
        }()
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            StatCell(label: "CPU busy", value: Fmt.pct(sample.cpuBusy), sub: Text("user \(Fmt.pct(sample.cpuUser)) · sys \(Fmt.pct(sample.cpuSys))"))
            StatCell(label: "P cores", value: Fmt.pct(sample.pcpuAvg), sub: Text("performance cluster"))
            StatCell(label: "E cores", value: Fmt.pct(sample.ecpuAvg), sub: Text("efficiency cluster"))
            StatCell(label: "Load", value: Fmt.number(sample.load1, digits: 2), sub: Text("\(Fmt.number(sample.load5, digits: 2)) · \(Fmt.number(sample.load15, digits: 2))"))
            StatCell(label: "RAM in use", value: Fmt.pct(sample.memPressure), sub: Text("\(Fmt.bytes(sample.ramUsed)) of \(Fmt.bytes(sample.memTotal))"))
            StatCell(label: "Swap", value: swapPct.map { Fmt.pct($0) } ?? "—", sub: Text("\(Fmt.bytes(sample.swapUsed)) of \(Fmt.bytes(sample.swapTotal))"))
        }
    }

    // MARK: - Cores

    private func coresPanel(_ sample: Sample) -> some View {
        let cores = sample.cores ?? []
        let maxFreq = max(cores.map { $0.freqMhz ?? 0 }.max() ?? 0, 1)
        let p = cores.filter { $0.tier == "P" }.count
        let e = cores.filter { $0.tier == "E" }.count
        return Panel("CPU cores", subtitle: "Per-core activity from macmon") {
            if cores.isEmpty {
                EmptyNote(text: "Per-core data unavailable (macmon)")
            } else {
                VStack(spacing: 3) {
                    ForEach(Array(cores.enumerated()), id: \.offset) { _, core in
                        let value = core.pct ?? 0
                        let tone: Tone = value >= 85 ? .crit : value >= 60 ? .warn : .neutral
                        HStack(spacing: 8) {
                            Text("\((core.tier ?? "?").uppercased())\(core.id.map { String($0) } ?? "")")
                                .font(Theme.mono(9, weight: .medium))
                                .foregroundStyle(core.tier == "P" ? Theme.purple : Theme.cyan)
                                .frame(width: 26, alignment: .leading)
                            MiniBar(fraction: value / 100, color: tone == .neutral ? Theme.primary : tone.color, width: 110)
                            Text("\(Fmt.pct(core.pct)) · \(core.freqMhz.map { Fmt.number($0 / 1000, digits: 2) + " GHz" } ?? "—")")
                                .font(Theme.mono(9.5))
                                .foregroundStyle(Theme.muted)
                            Spacer(minLength: 0)
                        }
                        .help("Core \(core.id ?? 0) · \(Fmt.number(core.freqMhz, digits: 0)) MHz")
                    }
                }
                Text("\(p) performance + \(e) efficiency cores · max clock seen \(Fmt.number(maxFreq / 1000, digits: 2)) GHz")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var cpuPanel: some View {
        Panel("CPU & load", subtitle: "Busy percentage, P/E clusters and 1-minute load") {
            ChartLegend(items: [
                ("CPU busy", Theme.primary),
                ("P cores", Theme.purple),
                ("E cores", Theme.cyan),
            ])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "CPU busy", key: "cpu_busy", color: Theme.primary, area: true),
                    ChartLine(name: "P cores", key: "pcpu_avg", color: Theme.purple, width: 1.0),
                    ChartLine(name: "E cores", key: "ecpu_avg", color: Theme.cyan, width: 1.0),
                ],
                height: 200,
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

    // MARK: - Memory

    private func compositionPanel(_ sample: Sample) -> some View {
        let total = max(sample.memTotal ?? 1, 1)
        let rows: [(String, Double?, Color)] = [
            ("Wired", sample.memWired, Theme.warning),
            ("Active", sample.memActive, Theme.primary),
            ("Compressed", sample.memCompressed, Theme.purple),
            ("Inactive (cache)", sample.memInactive, Theme.muted),
            ("Free", sample.memFree, Theme.success),
        ]
        let pressureTone: Tone = (sample.memPressure ?? 0) >= 92 ? .crit : (sample.memPressure ?? 0) >= 85 ? .warn : .neutral
        return Panel("Memory composition", subtitle: "vm_stat categories, measured") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("RAM in use")
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.text2)
                    Spacer()
                    Text("\(Fmt.bytes(sample.ramUsed)) / \(Fmt.bytes(sample.memTotal)) · \(Fmt.pct(sample.memPressure))")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted)
                }
                GaugeBar(fraction: (sample.memPressure ?? 0) / 100, tone: pressureTone)
                Text("macOS pressure level \(pressureLabel(sample.pressureLevel))")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        if let value = row.1 {
                            HStack(spacing: 8) {
                                Circle().fill(row.2).frame(width: 5, height: 5)
                                Text(row.0)
                                    .font(Theme.sans(10.5))
                                    .foregroundStyle(Theme.muted)
                                    .frame(width: 108, alignment: .leading)
                                MiniBar(fraction: value / total, color: row.2, width: 90)
                                Spacer()
                                Text(Fmt.bytes(value))
                                    .font(Theme.mono(9.5))
                                    .foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                Text("Categories come from vm_stat and can overlap; free includes speculative pages.")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var memoryByWorkload: some View {
        Panel("RAM by workload", subtitle: "Stacked footprint of process groups and kernel memory") {
            ChartLegend(items: [
                ("AI model", categoryColors["modello"]!),
                ("Agents", categoryColors["agenti"]!),
                ("System", categoryColors["sistema"]!),
                ("Apps", categoryColors["app"]!),
                ("Other", categoryColors["other"]!),
                ("Kernel / cache", categoryColors["unattributed"]!),
            ])
            StackedAreaChart(
                series: series,
                xDomain: store.windowDomain,
                groups: [
                    .init(name: "AI model", key: "mem_model", color: categoryColors["modello"]!),
                    .init(name: "Agents", key: "mem_agents", color: categoryColors["agenti"]!),
                    .init(name: "System", key: "mem_system", color: categoryColors["sistema"]!),
                    .init(name: "Apps", key: "mem_app", color: categoryColors["app"]!),
                    .init(name: "Other", key: "mem_other", color: categoryColors["other"]!),
                    .init(name: "Kernel / cache", key: "mem_unattributed", color: categoryColors["unattributed"]!),
                ],
                height: 200
            )
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - GPU / thermal / power

    private func gpuPanel(_ sample: Sample) -> some View {
        let total = sample.memTotal
        let memory = sample.gpuMemUsed
        let share: String = {
            guard let total, total > 0, let memory else { return "" }
            return " (\(Fmt.pct((memory / total) * 100)))"
        }()
        return Panel("GPU") {
            KeyValueGrid(rows: [
                ("Utilization", Fmt.pct(sample.gpuUsagePct)),
                ("Temperature", Fmt.temp(sample.gpuTemp)),
                ("Unified memory", Fmt.bytes(memory) + share),
                ("Power", Fmt.watt(sample.powerGpu)),
                ("Model footprint", Fmt.bytes(sample.memModel)),
            ])
            Text("GPU shares unified memory with the CPU, so model memory is not a separate allocation.")
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var thermalPanel: some View {
        Panel("Thermal", subtitle: "Die temperatures and fan") {
            ChartLegend(items: [("CPU", Theme.critical), ("GPU", Theme.warning)])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "CPU", key: "cpu_temp", color: Theme.critical),
                    ChartLine(name: "GPU", key: "gpu_temp", color: Theme.warning),
                ],
                height: 130,
                yLabel: { "\(Int($0))°" }
            )
            SparkStatRow(
                label: "Fan",
                value: "\(Fmt.integer(series.latest("fan_rpm"))) rpm",
                values: series.series("fan_rpm"),
                color: Theme.muted
            )
        }
        .frame(maxWidth: .infinity)
    }

    private var powerPanel: some View {
        Panel("Power", subtitle: "Wall draw and package breakdown") {
            ChartLegend(items: [
                ("Wall", Theme.primary),
                ("CPU", Theme.warning),
                ("GPU", Theme.pink),
                ("RAM", Theme.cyan),
            ])
            TimeSeriesChart(
                series: series,
                xDomain: store.windowDomain,
                lines: [
                    ChartLine(name: "Wall", key: "power_wall", color: Theme.primary),
                    ChartLine(name: "CPU", key: "power_cpu", color: Theme.warning),
                    ChartLine(name: "GPU", key: "power_gpu", color: Theme.pink),
                    ChartLine(name: "RAM", key: "power_ram", color: Theme.cyan, width: 1.0),
                ],
                height: 130,
                yLabel: { "\(Fmt.number($0, digits: 0))W" }
            )
        }
        .frame(maxWidth: .infinity)
    }

    private func pressureLabel(_ level: Int?) -> String {
        switch level {
        case 0: return "normal"
        case 1: return "warning"
        case 2: return "critical"
        default: return "unknown"
        }
    }
}
