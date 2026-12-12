import AppKit
import Combine
import CryptoKit
import Foundation
import Security

/// One published build, as described by `<server>/download/latest.json`.
struct UpdateRelease: Equatable, Identifiable {
    let version: String
    let minMacOS: String?
    let sha256: String
    let size: Int?
    let notes: String?
    let released: String?
    let downloadURL: URL

    var id: String { version }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(current: String)
    case available(UpdateRelease)
    case downloading(version: String)
    case verifying(version: String)
    case installing(version: String)
    case failed(String)
}

enum UpdateError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// Native update flow: latest.json -> download with progress -> SHA-256 ->
/// unzip -> version and signature checks -> detached swap and relaunch.
///
/// The app cannot replace its own bundle while it is running, so the final
/// step hands over to a short generated helper that waits for this process to
/// exit, swaps the bundle (with a backup) and opens the new build.
@MainActor
final class Updater: ObservableObject {
    static let currentVersion: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    private static let lastCheckKey = "lastUpdateCheck"

    @Published private(set) var state: UpdateState = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var lastCheck: Date? =
        UserDefaults.standard.object(forKey: Updater.lastCheckKey) as? Date

    var availableRelease: UpdateRelease? {
        if case .available(let release) = state { return release }
        return nil
    }

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var downloadDelegate: UpdateDownloadDelegate?
    private var workDirectory: URL?

    // MARK: - Checking

    /// Silent startup check, at most once every 24 hours.
    func autoCheckIfDue(serverURLString: String) {
        if let last = lastCheck, Date().timeIntervalSince(last) < 24 * 3600 { return }
        check(serverURLString: serverURLString, manual: false)
    }

    func check(serverURLString: String, manual: Bool = true) {
        guard let base = URL(string: serverURLString) else {
            state = .failed("The server address is not valid.")
            return
        }
        state = .checking
        progress = 0
        downloadedBytes = 0
        totalBytes = 0
        Task {
            do {
                let release = try await fetchLatest(base: base)
                let now = Date()
                UserDefaults.standard.set(now, forKey: Self.lastCheckKey)
                lastCheck = now
                if compareVersions(release.version, Self.currentVersion) > 0 {
                    state = .available(release)
                } else {
                    state = .upToDate(current: Self.currentVersion)
                }
            } catch {
                state = .failed(message(for: error))
            }
        }
    }

    private func fetchLatest(base: URL) async throws -> UpdateRelease {
        let url = base.appendingPathComponent("download/latest.json")
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.message("The server did not answer.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.message("No update feed at this address (HTTP \(http.statusCode)).")
        }
        let payload: LatestPayload
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            payload = try decoder.decode(LatestPayload.self, from: data)
        } catch {
            throw UpdateError.message("The update feed is not valid JSON.")
        }
        let downloadURL: URL
        if let relative = payload.url, let parsed = URL(string: relative, relativeTo: base) {
            downloadURL = parsed.absoluteURL
        } else {
            downloadURL = base.appendingPathComponent("download/Cruscotto-\(payload.version).zip")
        }
        return UpdateRelease(
            version: payload.version,
            minMacOS: payload.minMacos,
            sha256: payload.sha256,
            size: payload.size,
            notes: payload.notes,
            released: payload.released,
            downloadURL: downloadURL
        )
    }

    // MARK: - Installing

    func install() {
        guard case .available(let release) = state else { return }
        if let minimum = release.minMacOS, compareVersions(minimum, currentMacOS) > 0 {
            state = .failed("Cruscotto \(release.version) needs macOS \(minimum) or newer.")
            return
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cruscotto-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            state = .failed("Cannot create a temporary folder: \(error.localizedDescription)")
            return
        }
        workDirectory = directory
        let zip = directory.appendingPathComponent("Cruscotto-\(release.version).zip")

        state = .downloading(version: release.version)
        progress = 0
        downloadedBytes = 0
        totalBytes = Int64(release.size ?? 0)

        let delegate = UpdateDownloadDelegate(
            destination: zip,
            progress: { [weak self] written, expected in
                Task { @MainActor in
                    guard let self else { return }
                    self.downloadedBytes = written
                    if expected > 0 {
                        self.totalBytes = expected
                        self.progress = min(1, Double(written) / Double(expected))
                    }
                }
            },
            completion: { [weak self] result in
                Task { @MainActor in
                    await self?.finishDownload(result, release: release, directory: directory)
                }
            }
        )
        downloadDelegate = delegate

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.session = session
        let task = session.downloadTask(with: release.downloadURL)
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        downloadDelegate = nil
        if case .downloading = state {
            state = .idle
        } else if case .verifying = state {
            state = .idle
        }
        progress = 0
    }

    private func finishDownload(_ result: Result<URL, Error>, release: UpdateRelease, directory: URL) async {
        task = nil
        session?.finishTasksAndInvalidate()
        session = nil
        downloadDelegate = nil

        switch result {
        case .failure(let error):
            state = .failed("Download failed: \(message(for: error))")
        case .success(let zip):
            state = .verifying(version: release.version)
            do {
                let digest = try sha256(of: zip)
                guard digest.caseInsensitiveCompare(release.sha256) == .orderedSame else {
                    throw UpdateError.message("The downloaded file does not match its checksum.")
                }
                if let expected = release.size {
                    let actual = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? nil
                    guard actual == expected else {
                        throw UpdateError.message("The downloaded file has the wrong size.")
                    }
                }

                let unpacked = directory.appendingPathComponent("unpacked", isDirectory: true)
                guard try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0 else {
                    throw UpdateError.message("Cannot extract the downloaded build.")
                }
                let staged = unpacked.appendingPathComponent("Cruscotto.app")
                let stagedVersion = Bundle(path: staged.path)?
                    .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                guard stagedVersion == release.version else {
                    throw UpdateError.message("The archive contains version \(stagedVersion ?? "?") instead of \(release.version).")
                }
                guard signatureIsValid(staged) else {
                    throw UpdateError.message("The downloaded app has an invalid signature.")
                }

                state = .installing(version: release.version)
                try applyAndRelaunch(staged: staged, version: release.version)
            } catch {
                state = .failed(message(for: error))
            }
        }
    }

    private func applyAndRelaunch(staged: URL, version: String) throws {
        let destination = Bundle.main.bundleURL
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(".Cruscotto.app.bak")
        let helper = (workDirectory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("apply-update.sh")
        let reopenDashboard = NSApp.windows.contains { $0.isVisible && $0.title == "Cruscotto" }

        let script = """
        #!/bin/zsh
        set -euo pipefail
        pid="$1"
        src="$2"
        dst="$3"
        backup="$4"
        mode="${5:-menu}"
        log="$HOME/Library/Logs/Cruscotto/update.log"
        mkdir -p "$(dirname "$log")"
        exec >>"$log" 2>&1
        echo "[$(date)] waiting for pid $pid"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        rm -rf "$backup"
        if [[ -d "$dst" ]]; then mv "$dst" "$backup"; fi
        if ! ditto "$src" "$dst"; then
          rm -rf "$dst"
          [[ -d "$backup" ]] && mv "$backup" "$dst"
          echo "[$(date)] swap failed, previous app restored"
          exit 1
        fi
        xattr -dr com.apple.quarantine "$dst" 2>/dev/null || true
        rm -rf "$backup"
        echo "[$(date)] installed, relaunching"
        ( sleep 2; rm -rf "$(dirname "$src")" ) >/dev/null 2>&1 &
        if [[ "$mode" == "dashboard" ]]; then
          open -g "$dst" --args --dashboard
        else
          open -g "$dst"
        fi
        """

        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [
            helper.path,
            String(ProcessInfo.processInfo.processIdentifier),
            staged.path,
            destination.path,
            backup.path,
            reopenDashboard ? "dashboard" : "menu",
        ]
        try process.run()
        NSApp.terminate(nil)
    }

    // MARK: - Verification helpers

    private func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func signatureIsValid(_ bundle: URL) -> Bool {
        var code: SecStaticCode?
        if SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code {
            if SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess {
                return true
            }
        }
        // Ad-hoc signatures can be rejected by the strict static check; the
        // codesign tool proves the seal is intact without requiring a chain.
        return (try? run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bundle.path])) == 0
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private var currentMacOS: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// 1 when a > b, -1 when a < b, 0 when equal. Missing components count as 0.
    private func compareVersions(_ a: String, _ b: String) -> Int {
        let left = a.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let right = b.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r ? 1 : -1 }
        }
        return 0
    }

    private func message(for error: Error) -> String {
        if let updateError = error as? UpdateError {
            return updateError.errorDescription ?? "Unknown error."
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost,
                 NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost:
                return "The mini cannot be reached. Check Tailscale and the server address."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}

private struct LatestPayload: Decodable {
    let version: String
    let minMacos: String?
    let sha256: String
    let size: Int?
    let url: String?
    let notes: String?
    let released: String?
}

/// URLSession delegate kept outside the main actor: it only moves the finished
/// download and forwards progress to the Updater.
private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let destination: URL
    private let onProgress: (Int64, Int64) -> Void
    private let onComplete: (Result<URL, Error>) -> Void
    private var moveError: Error?

    init(destination: URL,
         progress: @escaping (Int64, Int64) -> Void,
         completion: @escaping (Result<URL, Error>) -> Void) {
        self.destination = destination
        self.onProgress = progress
        self.onComplete = completion
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onComplete(.failure(error))
        } else if let moveError {
            onComplete(.failure(moveError))
        } else {
            onComplete(.success(destination))
        }
    }
}
