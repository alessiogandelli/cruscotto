import SwiftUI
import Combine

@MainActor
final class SettingsModel: ObservableObject {
    @Published var url = ""
    @Published var testing = false
    @Published var testResult: String?
    @Published var testError: String?
    @Published var saveError: String?
}

struct SettingsView: View {
    let store: Store
    let closer: WindowCloser
    let openUpdates: () -> Void

    @StateObject private var model = SettingsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Server")
                    .font(Theme.sans(15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("The app is only a client: it reads the cruscotto server over HTTP. On this Mac the default is loopback; on another Mac use the Tailscale address.")
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("ADDRESS")
                    .font(Theme.sans(9, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Theme.muted2)
                TextField("http://127.0.0.1:8766", text: $model.url)
                    .textFieldStyle(.plain)
                    .font(Theme.mono(11))
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.deep)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                    )
                HStack(spacing: 8) {
                    Button(model.testing ? "Testing…" : "Test") { test() }
                        .disabled(model.testing || model.url.trimmingCharacters(in: .whitespaces).isEmpty)
                        .controlSize(.small)
                    Button("Use loopback") { model.url = Store.defaultServer }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    Spacer()
                    if let info = store.info {
                        Text("Current: \(info.displayName) · \(Fmt.clock(store.lastUpdate))")
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.muted2)
                    }
                }
                if let testResult = model.testResult {
                    Text(testResult)
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.success)
                        .lineLimit(2)
                }
                if let testError = model.testError {
                    Text(testError)
                        .font(Theme.sans(9.5))
                        .foregroundStyle(Theme.critical)
                        .lineLimit(3)
                }
                if let saveError = model.saveError {
                    Text(saveError)
                        .font(Theme.sans(9.5))
                        .foregroundStyle(Theme.critical)
                }
            }

            Text("Tailscale example: https://your-mac.your-tailnet.ts.net:8443 — the server stays on 127.0.0.1 and Tailscale publishes it.")
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted2)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(Theme.borderSoft)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Updates")
                        .font(Theme.sans(12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Version \(Updater.currentVersion). The app checks the mini and installs new builds itself.")
                        .font(Theme.sans(9.5))
                        .foregroundStyle(Theme.muted2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Check for updates…") { openUpdates() }
                    .controlSize(.small)
            }

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Cancel") { closer.close() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 500, height: 400)
        .background(Theme.bg)
        .preferredColorScheme(.dark)
        .onAppear {
            if model.url.isEmpty { model.url = store.serverURLString }
        }
    }

    private func test() {
        model.testing = true
        model.testResult = nil
        model.testError = nil
        let address = model.url.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let outcome = await store.probe(address)
            switch outcome {
            case .success(let text): model.testResult = "Reachable · \(text)"
            case .failure(let error): model.testError = error.localizedDescription
            }
            model.testing = false
        }
    }

    private func save() {
        model.saveError = nil
        let address = model.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.setBaseURL(address) else {
            model.saveError = "Use a full address such as http://127.0.0.1:8766"
            return
        }
        closer.close()
    }
}

/// Small bridge so the SwiftUI settings form can close its AppKit window.
final class WindowCloser {
    var close: () -> Void = {}
}
