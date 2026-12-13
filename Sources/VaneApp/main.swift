import AppKit
import Foundation
import VaneCore

let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--render-previews"), idx + 1 < args.count {
    let outDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
    var copyDir: URL?
    if let cIdx = args.firstIndex(of: "--copy-dir"), cIdx + 1 < args.count {
        copyDir = URL(fileURLWithPath: args[cIdx + 1], isDirectory: true)
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        do {
            try PreviewRenderer.renderAll(to: outDir, secondaryCopyDirURL: copyDir)
            exit(0)
        } catch {
            fputs("Preview render failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
} else {
    guard VaneIPCClient.send(.ping, timeoutSeconds: 0.25) != "PONG",
          let instanceLock = ConfigStore().acquireInstanceLock() else {
        fputs("Vane is already running.\n", stderr)
        exit(0)
    }
    _ = instanceLock

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        let coordinator = AppCoordinator()
        app.delegate = coordinator
        app.run()
    }
}
