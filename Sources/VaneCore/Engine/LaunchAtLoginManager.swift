import Foundation

public final class LaunchAtLoginManager: @unchecked Sendable {
    public static let defaultLabel = "com.lilongsky.vane"

    public static var defaultPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(defaultLabel).plist", isDirectory: false)
    }

    public let plistURL: URL
    public let label: String

    public init(plistURL: URL = LaunchAtLoginManager.defaultPlistURL, label: String = LaunchAtLoginManager.defaultLabel) {
        self.plistURL = plistURL
        self.label = label
    }

    public func isEnabled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Writes or removes the LaunchAgent plist (`RunAtLoad = true`) for future logins.
    /// Does NOT bootstrap/load the plist into the current session so toggling from Vane.app never spawns a duplicate live instance.
    public func setEnabled(_ enabled: Bool, executablePath: String? = nil, runLaunchctl: Bool = false) throws {
        if enabled {
            let resolvedExec = executablePath ?? resolvedDefaultExecutablePath()
            let parent = plistURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [resolvedExec],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } else {
            if runLaunchctl && FileManager.default.fileExists(atPath: plistURL.path) {
                runLaunchctlCommand(["unload", "-w", plistURL.path])
            }
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
        }
    }

    private func resolvedDefaultExecutablePath() -> String {
        let appBinary = "/Applications/Vane.app/Contents/MacOS/Vane"
        if FileManager.default.isExecutableFile(atPath: appBinary) {
            return appBinary
        }
        return Bundle.main.executablePath ?? appBinary
    }

    private func runLaunchctlCommand(_ arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        task.waitUntilExit()
    }
}
