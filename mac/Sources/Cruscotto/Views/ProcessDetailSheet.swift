import SwiftUI
import Combine

@MainActor
final class ProcessDetailModel: ObservableObject {
    @Published var detail: ProcessDetail?
    @Published var error: String?

    func load(store: Store, pid: Int) async {
        do {
            detail = try await store.fetchProcessDetail(pid: pid)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ProcessDetailSheet: View {
    let store: Store
    let pid: Int
    let name: String
    let onClose: () -> Void

    @StateObject private var model = ProcessDetailModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.detail?.name ?? name)
                        .font(Theme.sans(15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("PID \(pid)\(model.detail?.user.map { " · \($0)" } ?? "")")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.elevated)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(16)

            Rectangle().fill(Theme.borderSoft).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let error = model.error {
                        ErrorNote(title: "Cannot read this process", message: error)
                    } else if let detail = model.detail {
                        section("Identity") {
                            KeyValueGrid(rows: [
                                ("PID", String(detail.pid)),
                                ("Parent", detail.parent ?? "—"),
                                ("User", detail.user ?? "—"),
                                ("Category", categoryLabel(detail.category)),
                                ("State", detail.state ?? "—"),
                                ("Started", Fmt.dateTime(detail.started)),
                                ("Elapsed", Fmt.uptime(detail.elapsedS)),
                            ])
                        }

                        section("Resources") {
                            KeyValueGrid(rows: [
                                ("CPU", Fmt.pct(detail.cpuPct)),
                                ("Memory (\(detail.measured ?? "rss"))", Fmt.bytes(detail.bytes)),
                                ("Resident RSS", Fmt.bytes(detail.rss)),
                                ("Virtual size", Fmt.bytes(detail.vsz)),
                                ("Disk I/O", "Not available without root access"),
                            ])
                        }

                        section("Path") {
                            codeBlock(detail.path)
                        }

                        section("Command line") {
                            codeBlock(detail.command)
                        }

                        section("Children") {
                            let children = detail.children ?? []
                            if children.isEmpty {
                                Text("No direct children.")
                                    .font(Theme.sans(11))
                                    .foregroundStyle(Theme.muted2)
                            } else {
                                FlowChips(items: children.map { "\($0.name) · \($0.pid)" })
                            }
                        }

                        section("Listening TCP ports") {
                            let ports = detail.ports ?? []
                            if ports.isEmpty {
                                Text(detail.portsAvailable == true
                                     ? "No listening TCP ports visible."
                                     : "Port information unavailable.")
                                    .font(Theme.sans(11))
                                    .foregroundStyle(Theme.muted2)
                            } else {
                                FlowChips(items: ports)
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Loading process detail…")
                                .font(Theme.sans(11))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                .padding(16)
            }

            Rectangle().fill(Theme.borderSoft).frame(height: 1)
            HStack {
                Text("Read-only detail. Per-process disk I/O needs root access.")
                    .font(Theme.sans(9.5))
                    .foregroundStyle(Theme.muted2)
                Spacer()
                Button("Close") { onClose() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
        }
        .frame(width: 580, height: 660)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .task { await model.load(store: store, pid: pid) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(Theme.sans(9.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(Theme.muted2)
            content()
        }
    }

    private func codeBlock(_ text: String?) -> some View {
        Text(text?.isEmpty == false ? text! : "—")
            .font(Theme.mono(10))
            .foregroundStyle(Theme.text2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.deep)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
            )
    }

    private func categoryLabel(_ id: String?) -> String {
        switch id {
        case "modello": return "AI model"
        case "agenti": return "Coding agent"
        case "sistema": return "System"
        case "app": return "Apps and others"
        default: return id ?? "—"
        }
    }
}

/// Chip grid that wraps like the web drawer.
private struct FlowChips: View {
    let items: [String]

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 120), spacing: 6, alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Text(item)
                    .font(Theme.mono(9.5))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.elevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                    )
            }
        }
    }
}
