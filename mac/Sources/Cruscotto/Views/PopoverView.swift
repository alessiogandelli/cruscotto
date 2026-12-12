import SwiftUI
import AppKit

struct PopoverView: View {
    let store: Store
    let actions: AppActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.borderSoft).frame(height: 1)

            if let sample = store.sample {
                VStack(alignment: .leading, spacing: 10) {
                    hero(sample)
                    secondary(sample)
                    healthReasons
                    topProcesses(sample)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)
            } else {
                offline
                    .padding(14)
            }

            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            footer
        }
        .frame(width: 352)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Theme.elevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                )
                .overlay(
                    Image(systemName: "macmini")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.primary)
                )
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(store.info?.displayName ?? "Mac mini")
                    .font(Theme.sans(12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                HStack(spacing: 4) {
                    Dot(tone: store.connected ? .ok : (store.loading ? .warn : .crit), live: store.connected)
                    Text(store.connected
                         ? "live · \(store.connectionText)"
                         : (store.loading ? "connecting…" : "offline"))
                        .font(Theme.mono(9))
                        .foregroundStyle(Theme.muted2)
                }
            }
            Spacer()
            Chip(text: store.health.label, tone: store.health.tone)
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
    }

    // MARK: - Hero numbers

    private func hero(_ sample: Sample) -> some View {
        let ram = Fmt.bytesParts(sample.ramUsed)
        let temp = sample.cpuTemp
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("RAM")
                    .font(Theme.sans(9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Theme.muted2)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(ram.value)
                        .font(Theme.mono(25, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(ram.unit)
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.muted)
                }
                Text("\(Fmt.pct(sample.memPressure)) of \(Fmt.bytes(sample.memTotal))")
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted)
                GaugeBar(
                    fraction: (sample.memPressure ?? 0) / 100,
                    tone: (sample.memPressure ?? 0) >= 92 ? .crit : (sample.memPressure ?? 0) >= 85 ? .warn : .neutral
                )
                .frame(width: 140)
                .padding(.top, 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 3) {
                Text("TEMP")
                    .font(Theme.sans(9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Theme.muted2)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(temp.map { Fmt.integer($0) } ?? "—")
                        .font(Theme.mono(25, weight: .semibold))
                        .foregroundStyle((temp ?? 0) >= 85 ? Theme.warning : Theme.text)
                    Text("°C")
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.muted)
                }
                Text("GPU \(Fmt.temp(sample.gpuTemp))")
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted)
                Text("fan \(sample.fanRpm.map { Fmt.integer($0) } ?? "—") rpm")
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted2)
            }
            .frame(width: 130, alignment: .leading)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    private func secondary(_ sample: Sample) -> some View {
        let grid = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        let diskUsedPct: Double? = {
            guard let total = sample.diskTotal, total > 0, let used = sample.diskUsed else { return nil }
            return (used / total) * 100
        }()
        return LazyVGrid(columns: grid, alignment: .leading, spacing: 8) {
            miniStat("CPU", Fmt.pct(sample.cpuBusy), "load \(Fmt.number(sample.load1, digits: 2))")
            miniStat("Power", Fmt.watt(sample.powerWall), "\(Fmt.watt(sample.powerCpu)) CPU")
            miniStat("Disk used", diskUsedPct.map { Fmt.pct($0) } ?? "—", "\(Fmt.bytes(sample.diskFree)) free")
            miniStat("Network", Fmt.rate((sample.netInRate ?? 0) + (sample.netOutRate ?? 0)), "↓ \(Fmt.rate(sample.netInRate))")
        }
    }

    private func miniStat(_ label: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(Theme.sans(8.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.muted2)
            Text(value)
                .font(Theme.mono(12, weight: .medium))
                .foregroundStyle(Theme.text2)
            Text(sub)
                .font(Theme.mono(8.5))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }

    private var healthReasons: some View {
        HStack(spacing: 5) {
            ForEach(store.health.reasons.prefix(2)) { reason in
                Text(reason.text)
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.015))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
                    )
            }
            Spacer(minLength: 0)
        }
    }

    private func topProcesses(_ sample: Sample) -> some View {
        let rows = Array((sample.processes ?? []).prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            Text("TOP BY CPU")
                .font(Theme.sans(8.5, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(Theme.muted2)
                .padding(.bottom, 2)
            ForEach(rows) { row in
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Fmt.number(row.cpuPct, digits: 0))%")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 3)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Theme.borderSoft).frame(height: 1)
                }
            }
        }
    }

    private var offline: some View {
        VStack(alignment: .leading, spacing: 10) {
            ErrorNote(
                title: "Server not reachable",
                message: store.errorText ?? "No answer from \(store.serverURLString)."
            )
            Text(store.serverURLString)
                .font(Theme.mono(9.5))
                .foregroundStyle(Theme.muted2)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 8) {
                Button("Retry") { store.refresh() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Configure server…") { actions.openSettings() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                actions.openDashboard()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 10, weight: .medium))
                    Text("Dashboard")
                        .font(Theme.sans(11, weight: .medium))
                }
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.primary)
                )
            }
            .buttonStyle(.plain)
            .keyboardShortcut("d", modifiers: .command)

            Spacer()

            Button {
                actions.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Server address and settings")

            Menu {
                Button("Open web dashboard") { actions.openWeb() }
                Button("Open in browser (Copilot)") { actions.openWeb() }
                Divider()
                Button("Restart server service") { actions.restartServer() }
                Button("Open server logs") {
                    NSWorkspace.shared.open(ServerControl.logDirectory)
                }
                Divider()
                Button("Quit Cruscotto") { actions.quit() }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }
}
