import SwiftUI

struct UpdateView: View {
    @ObservedObject var updater: Updater
    let store: Store
    let closer: WindowCloser

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            content
            Spacer(minLength: 0)
            footer
        }
        .padding(18)
        .frame(width: 520, height: 380)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear {
            switch updater.state {
            case .idle, .upToDate, .failed:
                updater.check(serverURLString: store.serverURLString, manual: false)
            default:
                break
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.primary)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.primary.opacity(0.12))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text("Software Update")
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("Cruscotto \(Updater.currentVersion) · updates come from \(serverLabel)")
                    .font(Theme.sans(10))
                    .foregroundStyle(Theme.muted2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch updater.state {
        case .idle, .checking:
            busy("Looking for the latest build…")

        case .upToDate(let current):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Theme.success)
                    Text("Cruscotto \(current) is up to date")
                        .font(Theme.sans(12.5, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
                Text("The mini publishes the latest build at /download/latest.json. Nothing to install right now.")
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .available(let release):
            available(release)

        case .downloading(let version):
            VStack(alignment: .leading, spacing: 10) {
                Text("Downloading Cruscotto \(version)…")
                    .font(Theme.sans(12.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                ProgressView(value: updater.progress)
                    .progressViewStyle(.linear)
                    .tint(Theme.primary)
                HStack {
                    Text("\(Fmt.bytes(Double(updater.downloadedBytes))) of \(Fmt.bytes(Double(updater.totalBytes)))")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted2)
                    Spacer()
                    Text(Fmt.pct(updater.progress * 100, digits: 0))
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted2)
                }
            }

        case .verifying:
            busy("Verifying checksum and signature…")

        case .installing:
            busy("Installing… the app will close and reopen.")

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                ErrorNote(title: "Update failed", message: message)
                Button("Try again") {
                    updater.check(serverURLString: store.serverURLString)
                }
                .controlSize(.small)
            }
        }
    }

    private func available(_ release: UpdateRelease) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Cruscotto \(release.version) is available")
                    .font(Theme.sans(12.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                Chip(text: "installed \(Updater.currentVersion)", tone: .muted)
                Spacer()
            }
            HStack(spacing: 10) {
                if let size = release.size {
                    Text(Fmt.bytes(Double(size)))
                }
                if let released = release.released {
                    Text(Fmt.dateTime(released))
                }
                if let minimum = release.minMacOS {
                    Text("macOS \(minimum)+")
                }
            }
            .font(Theme.mono(9.5))
            .foregroundStyle(Theme.muted2)

            if let notes = release.notes, !notes.isEmpty {
                ScrollView {
                    Text(notes)
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.text2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 86)
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.deep)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.borderSoft, lineWidth: 1)
                )
            }

            HStack(spacing: 8) {
                Button("Install and restart") {
                    updater.install()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.primary)
                .keyboardShortcut(.defaultAction)
                Button("Later") { closer.close() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(Theme.sans(11.5))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Last check \(Fmt.relative(updater.lastCheck))")
                    .font(Theme.mono(9))
                    .foregroundStyle(Theme.muted2)
                Text("The update is verified with SHA-256 and a code signature before installing.")
                    .font(Theme.sans(9))
                    .foregroundStyle(Theme.muted2)
            }
            Spacer()
            if case .downloading = updater.state {
                Button("Cancel") { updater.cancel() }
                    .controlSize(.small)
            }
            Button("Check now") {
                updater.check(serverURLString: store.serverURLString)
            }
            .controlSize(.small)
            .disabled(isBusy)
            Button("Close") { closer.close() }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
    }

    private var isBusy: Bool {
        switch updater.state {
        case .checking, .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    private var serverLabel: String {
        guard let url = URL(string: store.serverURLString) else { return store.serverURLString }
        return url.host ?? store.serverURLString
    }
}
