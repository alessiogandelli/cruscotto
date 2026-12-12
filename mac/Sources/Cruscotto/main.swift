import AppKit

// main.swift runs on the main thread; the wrapper makes that explicit to the
// compiler because the app delegate and the store are MainActor-isolated.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let appDelegate = AppDelegate()
    application.delegate = appDelegate
    application.setActivationPolicy(.accessory)
    application.run()
}
