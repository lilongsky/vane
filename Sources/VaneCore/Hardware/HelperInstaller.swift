import CryptoKit
import Darwin
import Foundation

public struct HelperInstallResult: Equatable, Sendable {
    public let success: Bool
    public let message: String

    public init(success: Bool, message: String) {
        self.success = success
        self.message = message
    }
}

public enum HelperInstaller {
    public static let helperLabel = "com.lilongsky.vane.smc-helper"
    public static let helperBinaryPath = "/Library/PrivilegedHelperTools/com.lilongsky.vane.smc-helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.lilongsky.vane.smc-helper.plist"
    public static let socketPath = HelperClient.defaultSocketPath

    public static var isInstalledOnDisk: Bool {
        var binStat = stat()
        var plistStat = stat()
        guard Darwin.lstat(helperBinaryPath, &binStat) == 0,
              (binStat.st_mode & S_IFMT) == S_IFREG,
              binStat.st_uid == 0,
              (binStat.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            return false
        }
        guard Darwin.lstat(launchDaemonPlistPath, &plistStat) == 0,
              (plistStat.st_mode & S_IFMT) == S_IFREG,
              plistStat.st_uid == 0,
              (plistStat.st_mode & (S_IWGRP | S_IWOTH)) == 0 else {
            return false
        }
        return true
    }

    public static func restoreAutomaticMode(client: HelperControlling = HelperClient()) -> Bool {
        client.restoreAutomatic(fanIndex: nil)
    }

    public static func install(
        prebuiltBinaryPath: String? = nil,
        helperSourcePath: String? = nil
    ) -> HelperInstallResult {
        let fm = FileManager.default
        let appSupportBase = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let stagingParent = appSupportBase.appendingPathComponent("Vane/Staging", isDirectory: true)
        do {
            try fm.createDirectory(
                at: stagingParent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return HelperInstallResult(success: false, message: "Failed to create staging directory: \(error.localizedDescription)")
        }

        let tempDir = stagingParent.appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return HelperInstallResult(success: false, message: "Failed to create private staging directory: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: tempDir) }

        let stagedBinary = tempDir.appendingPathComponent(helperLabel)

        if let binary = locatePrebuiltBinary(explicitPath: prebuiltBinaryPath) {
            do {
                try fm.copyItem(atPath: binary, toPath: stagedBinary.path)
            } catch {
                return HelperInstallResult(success: false, message: "Failed to stage helper binary: \(error.localizedDescription)")
            }
        } else if let source = locateHelperSource(explicitPath: helperSourcePath) {
            let compileResult = compileHelper(sourcePath: source, outputPath: stagedBinary.path)
            if !compileResult.success {
                return compileResult
            }
        } else {
            return HelperInstallResult(
                success: false,
                message: "Could not locate prebuilt helper binary or Sources/Helper/vane_smc_helper.c."
            )
        }

        guard let stagedData = try? Data(contentsOf: stagedBinary), !stagedData.isEmpty else {
            return HelperInstallResult(success: false, message: "Failed to read staged helper binary for integrity verification.")
        }
        let expectedDigest = SHA256.hash(data: stagedData).map { String(format: "%02x", $0) }.joined()

        let uid = getuid()
        let rootScript = buildRootInstallScript(
            stagedBinaryPath: stagedBinary.path,
            expectedSHA256: expectedDigest,
            allowUID: uid
        )

        let execResult = runPrivilegedScript(rootScript)
        if !execResult.success {
            return execResult
        }

        let client = HelperClient(socketPath: socketPath, timeoutSeconds: 0.5)
        for _ in 0..<30 {
            let status = client.ping()
            if status.reachable {
                return HelperInstallResult(
                    success: true,
                    message: "Installed and connected (\(status.fanCount) fan(s))."
                )
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        return HelperInstallResult(
            success: false,
            message: "Helper installed, but socket did not become reachable at \(socketPath)."
        )
    }

    private static var hasAnyArtifactOnDisk: Bool {
        var st = stat()
        return Darwin.lstat(helperBinaryPath, &st) == 0 ||
            Darwin.lstat(launchDaemonPlistPath, &st) == 0 ||
            Darwin.lstat(socketPath, &st) == 0
    }

    public static func uninstall() -> HelperInstallResult {
        let artifactsPresent = hasAnyArtifactOnDisk
        let client = HelperClient(socketPath: socketPath, timeoutSeconds: 0.5)
        let status = client.ping()
        var restoredBeforeStop = false
        if status.reachable {
            restoredBeforeStop = restoreAutomaticMode(client: client)
            if !restoredBeforeStop {
                return HelperInstallResult(
                    success: false,
                    message: "Failed to restore automatic fan mode before uninstalling helper."
                )
            }
        } else if !artifactsPresent {
            return HelperInstallResult(
                success: true,
                message: "Privileged SMC helper is not installed."
            )
        }

        let rootScript = """
        set -euo pipefail
        \(safeBootoutSnippet)
        rm -f \(shellQuote(launchDaemonPlistPath)) \(shellQuote(helperBinaryPath)) \(shellQuote(socketPath))
        """

        let execResult = runPrivilegedScript(rootScript)
        if !execResult.success {
            return execResult
        }
        let msg = restoredBeforeStop
            ? "Uninstalled privileged SMC helper and restored automatic mode."
            : "Uninstalled helper (socket was unreachable; hardware automatic state could not be pre-verified)."
        return HelperInstallResult(success: true, message: msg)
    }

    private static var safeBootoutSnippet: String {
        """
        if ! BOOTOUT_OUT="$(launchctl bootout system/\(helperLabel) 2>&1)"; then
          case "$BOOTOUT_OUT" in
            *"Could not find specified service"*|*"No such process"*|*"No such file or directory"*|*"Not found"*)
              ;;
            *)
              echo "$BOOTOUT_OUT" >&2
              exit 1
              ;;
          esac
        fi
        """
    }

    // MARK: - Script Builders (Testable)

    public static func buildRootInstallScript(
        stagedBinaryPath: String,
        expectedSHA256: String,
        allowUID: uid_t
    ) -> String {
        let plist = launchDaemonPlist(allowUID: allowUID)
        return """
        set -euo pipefail
        ROOT_TMP="$(/usr/bin/mktemp -d /var/root/.vane-install.XXXXXX)"
        chmod 0700 "$ROOT_TMP"
        trap 'rm -rf "$ROOT_TMP"' EXIT

        cp -f \(shellQuote(stagedBinaryPath)) "$ROOT_TMP/helper"
        chown root:wheel "$ROOT_TMP/helper"
        chmod 0755 "$ROOT_TMP/helper"

        ACTUAL_HASH="$(/usr/bin/shasum -a 256 "$ROOT_TMP/helper" | /usr/bin/awk '{print $1}')"
        if [ "$ACTUAL_HASH" != \(shellQuote(expectedSHA256)) ]; then
          echo "Helper binary SHA-256 verification failed" >&2
          exit 1
        fi

        cat > "$ROOT_TMP/plist" <<'PLIST_EOF'
        \(plist)
        PLIST_EOF
        chown root:wheel "$ROOT_TMP/plist"
        chmod 0644 "$ROOT_TMP/plist"

        install -d -m 0755 -o root -g wheel /Library/PrivilegedHelperTools
        install -m 0755 -o root -g wheel "$ROOT_TMP/helper" \(shellQuote(helperBinaryPath))
        install -m 0644 -o root -g wheel "$ROOT_TMP/plist" \(shellQuote(launchDaemonPlistPath))
        \(safeBootoutSnippet)
        rm -f \(shellQuote(socketPath))
        launchctl bootstrap system \(shellQuote(launchDaemonPlistPath))
        """
    }

    public static func buildAppleScript(forShellScript script: String) -> String {
        let b64 = Data(script.utf8).base64EncodedString()
        return "do shell script \"echo '\(b64)' | /usr/bin/base64 -D | /bin/bash -s\" with administrator privileges"
    }

    // MARK: - Private Helpers

    private static func locatePrebuiltBinary(explicitPath: String?) -> String? {
        let fm = FileManager.default
        if let explicitPath, fm.isExecutableFile(atPath: explicitPath) {
            return explicitPath
        }
        if let resPath = Bundle.main.path(forResource: helperLabel, ofType: nil),
           fm.isExecutableFile(atPath: resPath) {
            return resPath
        }
        let bundleRes = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/\(helperLabel)").path
        if fm.isExecutableFile(atPath: bundleRes) {
            return bundleRes
        }
        if let exeDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let siblingRes = exeDir.deletingLastPathComponent()
                .appendingPathComponent("Resources/\(helperLabel)").path
            if fm.isExecutableFile(atPath: siblingRes) {
                return siblingRes
            }
        }
        return nil
    }

    private static func locateHelperSource(explicitPath: String?) -> String? {
        let fm = FileManager.default
        if let explicitPath, fm.fileExists(atPath: explicitPath) {
            return explicitPath
        }
        if let resPath = Bundle.main.path(forResource: "vane_smc_helper", ofType: "c"),
           fm.fileExists(atPath: resPath) {
            return resPath
        }

        var searchRoots: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        ]
        if let exeURL = Bundle.main.executableURL {
            searchRoots.append(exeURL.deletingLastPathComponent())
        }

        for root in searchRoots {
            var dir = root
            for _ in 0..<6 {
                let candidate = dir.appendingPathComponent("Sources/Helper/vane_smc_helper.c").path
                if fm.fileExists(atPath: candidate) {
                    return candidate
                }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        return nil
    }

    private static func compileHelper(sourcePath: String, outputPath: String) -> HelperInstallResult {
        let universalArgs = [
            "-Wall", "-Wextra", "-Werror", "-O2",
            "-arch", "arm64", "-arch", "x86_64",
            "-mmacosx-version-min=13.0",
            "-framework", "IOKit", "-framework", "CoreFoundation",
            sourcePath, "-o", outputPath
        ]
        if runProcess("/usr/bin/clang", arguments: universalArgs).success {
            return HelperInstallResult(success: true, message: "Compiled universal helper.")
        }

        let nativeArgs = [
            "-Wall", "-Wextra", "-Werror", "-O2",
            "-mmacosx-version-min=13.0",
            "-framework", "IOKit", "-framework", "CoreFoundation",
            sourcePath, "-o", outputPath
        ]
        let native = runProcess("/usr/bin/clang", arguments: nativeArgs)
        if native.success {
            return HelperInstallResult(success: true, message: "Compiled native helper.")
        }
        return HelperInstallResult(success: false, message: "Failed to compile helper: \(native.message)")
    }

    private static func launchDaemonPlist(allowUID: uid_t) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(helperLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(helperBinaryPath)</string>
                <string>--socket</string>
                <string>\(socketPath)</string>
                <string>--allow-uid</string>
                <string>\(allowUID)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ThrottleInterval</key>
            <integer>2</integer>
        </dict>
        </plist>
        """
    }

    private static func runPrivilegedScript(_ rootScript: String) -> HelperInstallResult {
        if geteuid() == 0 {
            return runProcess("/bin/bash", arguments: ["-c", rootScript])
        }
        let appleScript = buildAppleScript(forShellScript: rootScript)
        return runProcess("/usr/bin/osascript", arguments: ["-e", appleScript])
    }

    private static func runProcess(_ executable: String, arguments: [String]) -> HelperInstallResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return HelperInstallResult(success: false, message: error.localizedDescription)
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus == 0 {
            return HelperInstallResult(success: true, message: "OK")
        }
        return HelperInstallResult(
            success: false,
            message: errText.isEmpty ? "Process exited with status \(process.terminationStatus)" : errText
        )
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
