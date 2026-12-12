import Foundation
import Observation

/// Closures the SwiftUI panels use to reach AppKit window/menu actions.
@MainActor
@Observable
final class AppActions {
    var openDashboard: () -> Void = {}
    var openSettings: () -> Void = {}
    var openUpdates: () -> Void = {}
    var openCopilot: () -> Void = {}
    var openWeb: () -> Void = {}
    var restartServer: () -> Void = {}
    var quit: () -> Void = {}
}

enum ServerControl {
    static let label = "com.cruscotto.server"

    static var logDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Cruscotto", isDirectory: true)
    }

    static func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(getuid())/\(label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    static func isInstalled() -> Bool {
        FileManager.default.fileExists(
            atPath: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents/\(label).plist").path
        )
    }
}
