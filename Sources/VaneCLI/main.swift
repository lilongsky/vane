import Foundation
import VaneCore

struct CLIError: Error, CustomStringConvertible {
    let description: String
}

func makeJSONEncoder() -> JSONEncoder {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    enc.dateEncodingStrategy = .iso8601
    return enc
}

func printJSON<T: Encodable>(_ value: T) throws {
    let data = try makeJSONEncoder().encode(value)
    if let s = String(data: data, encoding: .utf8) {
        print(s)
    }
}

func formatMinute(_ m: Int) -> String {
    let c = ((m % 1440) + 1440) % 1440
    return String(format: "%02d:%02d", c / 60, c % 60)
}

func printUsage() {
    print("""
    vanectl — Vane Thermal Control CLI

    Usage:
      vanectl status [--json]
      vanectl sensors [--json]
      vanectl fans [--json]
      vanectl profiles
      vanectl override <profile|fixed:RPM> [minutes]
      vanectl resume
      vanectl auto
      vanectl schedule
      vanectl export [--profile <id>] [--code] [--output <file>]
      vanectl import <file-or-code-or--> [--no-adapt] [--replace]
      vanectl benchmark
    """)
}

func formatPMUSummary(_ snap: ThermalSnapshot) -> String {
    if let die = snap.pmuDieMax, die > snap.pmuMax + 1.0 {
        return String(format: "%.1f°C (die %.1f°C)", snap.pmuMax, die)
    }
    return String(format: "%.1f°C", snap.pmuMax)
}

func formatAmbientSummary(_ snap: ThermalSnapshot) -> String {
    snap.hasAmbientTelemetry ? String(format: "%.1f°C", snap.ambientTemp) : "无进风探头 (N/A)"
}

func runCLI() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else {
        printUsage()
        return
    }
    let hasJSON = args.contains("--json")
    let store = ConfigStore()

    switch cmd {
    case "help", "-h", "--help":
        printUsage()

    case "status":
        if let live = VaneIPCClient.fetchLiveStatus(socketURL: store.socketURL) {
            if hasJSON {
                try printJSON(live)
                return
            }
            print("Vane Live Daemon (PID \(live.pid), RSS \(String(format: "%.2f MB", Double(live.rssKB) / 1024.0)))")
            print("Hardware:   \(live.hardware.machineName) (\(live.hardware.modelIdentifier)) · \(live.hardware.chipName)")
            print("Topology:   \(live.decision.topology.displayNameEN)")
            print("Profile:    \(live.decision.activeProfileNameEN) (\(live.decision.activeProfileID)) [\(live.decision.reason)]")
            print("Driver:     \(live.decision.primaryDriver) · Safety=\(live.decision.safetyActive ? "ACTIVE" : "OK")")
            print(String(
                format: "Temps:      CPU=%.1f°C (eff %.1f°C) | GPU=%.1f°C | PMU=%@ | SSD=%.1f°C | Ambient=%@",
                live.snapshot.cpuHot,
                live.decision.effectiveCPUC,
                live.snapshot.gpuHot,
                formatPMUSummary(live.snapshot) as NSString,
                live.snapshot.ssdMax,
                formatAmbientSummary(live.snapshot) as NSString
            ))
            for fan in live.snapshot.fans {
                let target = fan.index < live.decision.perFanTargetRPM.count ? live.decision.perFanTargetRPM[fan.index] : fan.targetRPM
                print(String(
                    format: "Fan %d:      %.0f RPM -> %.0f RPM (range %.0f–%.0f, mode=%@)",
                    fan.index, fan.actualRPM, target, fan.minRPM, fan.maxRPM,
                    fan.mode == .manual ? "manual" : "auto"
                ))
            }
            print("Helper:     \(live.helper.reachable ? "connected v\(live.helper.version)" : "unreachable")")
            return
        }

        // Fallback: sample hardware directly when Vane.app is not running
        let hw = SMCHardwareProvider()
        let snap = hw.sampleSnapshot()
        let cfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
        let engine = ThermalEngine()
        if let ov = store.loadOverride() {
            engine.setOverride(ov)
        }
        let dec = engine.evaluate(snapshot: snap, config: cfg)
        let helperStatus = HelperClient().ping()
        let status = VaneStatusSnapshot(
            pid: 0,
            rssKB: 0,
            hardware: snap.hardware,
            snapshot: snap,
            decision: dec,
            helper: helperStatus,
            overrideState: engine.currentOverride()
        )
        if hasJSON {
            try printJSON(status)
            return
        }
        print("Vane.app not running (direct hardware snapshot)")
        print("Hardware:   \(snap.hardware.machineName) (\(snap.hardware.modelIdentifier)) · \(snap.hardware.chipName)")
        print("Topology:   \(dec.topology.displayNameEN)")
        print("Profile:    \(dec.activeProfileNameEN) (\(dec.activeProfileID)) [\(dec.reason)]")
        print(String(
            format: "Temps:      CPU=%.1f°C | GPU=%.1f°C | PMU=%@ | SSD=%.1f°C | Ambient=%@",
            snap.cpuHot, snap.gpuHot, formatPMUSummary(snap) as NSString, snap.ssdMax, formatAmbientSummary(snap) as NSString
        ))
        for fan in snap.fans {
            print(String(
                format: "Fan %d:      %.0f RPM (target %.0f, range %.0f–%.0f, mode=%@)",
                fan.index, fan.actualRPM, fan.targetRPM, fan.minRPM, fan.maxRPM,
                fan.mode == .manual ? "manual" : "auto"
            ))
        }
        print("Helper:     \(helperStatus.reachable ? "connected v\(helperStatus.version)" : "unreachable")")

    case "sensors":
        let snap = SMCHardwareProvider().sampleSnapshot()
        if hasJSON {
            try printJSON(snap.sensors)
            return
        }
        print("Sensors (\(snap.sensors.count) readings on \(snap.hardware.modelIdentifier)):")
        for s in snap.sensors.sorted(by: { $0.domain.rawValue < $1.domain.rawValue || ($0.domain == $1.domain && $0.key < $1.key) }) {
            print(String(format: "  %-6s  %-10s  %6.2f°C  [%s]  %@",
                         (s.key as NSString).utf8String ?? "",
                         (s.domain.rawValue as NSString).utf8String ?? "",
                         s.celsius,
                         (s.source as NSString).utf8String ?? "",
                         s.label))
        }

    case "fans":
        let snap = SMCHardwareProvider().sampleSnapshot()
        let helper = HelperClient().ping()
        if hasJSON {
            struct FansPayload: Encodable {
                let helper: HelperStatus
                let fans: [FanReading]
            }
            try printJSON(FansPayload(helper: helper, fans: snap.fans))
            return
        }
        print("SMC Helper: \(helper.reachable ? "reachable (v\(helper.version), manual_mask=\(helper.manualMask))" : "unreachable")")
        if snap.fans.isEmpty {
            print("No fans detected (passive topology).")
        } else {
            for f in snap.fans {
                print(String(
                    format: "  Fan %d (%@): actual=%.0f RPM, target=%.0f RPM, range=[%.0f, %.0f], mode=%@, zeroRPM=%@",
                    f.index, f.label, f.actualRPM, f.targetRPM, f.minRPM, f.maxRPM,
                    f.mode == .manual ? "manual" : "auto",
                    f.supportsZeroRPM ? "yes" : "no"
                ))
            }
        }

    case "profiles":
        let hw = SMCHardwareProvider()
        let snap = hw.sampleSnapshot()
        let cfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
        let activeID = VaneIPCClient.fetchLiveStatus(socketURL: store.socketURL)?.decision.activeProfileID ?? cfg.defaultProfileID
        for p in cfg.profiles {
            let mark = p.id == activeID ? "*" : " "
            print(String(
                format: "%@ %-16s  %@ (%@)  [%.0f–%.0f RPM]",
                mark, (p.id as NSString).utf8String ?? "",
                p.displayNameEN, p.displayNameZH, p.minRPM, p.maxRPM
            ))
        }

    case "override":
        let positional = args.dropFirst().filter { !$0.hasPrefix("-") }
        guard let mode = positional.first else {
            throw CLIError(description: "Usage: vanectl override <profile|fixed:RPM> [minutes]")
        }
        if mode.hasPrefix("fixed:") {
            let rawRPM = String(mode.dropFirst(6))
            guard let rpm = Double(rawRPM), rpm.isFinite, rpm >= 0, rpm <= 15000 else {
                throw CLIError(description: "Invalid fixed RPM '\(rawRPM)'. Expected finite value in 0...15000.")
            }
        }
        var minutes: Double?
        if positional.count >= 2 {
            guard let parsed = Double(positional[1]), parsed.isFinite, parsed > 0, parsed <= 10080 else {
                throw CLIError(description: "Invalid override duration '\(positional[1])'. Expected finite minutes > 0.")
            }
            minutes = parsed
        }
        let durationSec = minutes.map { $0 * 60.0 }
        let expiresAt = durationSec.map { Date().addingTimeInterval($0) }
        try store.saveOverride(OverrideState(mode: mode, expiresAt: expiresAt), notify: true)
        if let reply = VaneIPCClient.send(.setOverride(mode: mode, minutes: minutes), socketURL: store.socketURL) {
            if reply.hasPrefix("ERR") {
                throw CLIError(description: "Vane.app rejected override: \(reply)")
            }
            print("Live override applied (\(mode)\(minutes.map { " for \(Int($0))m" } ?? "")): \(reply)")
        } else {
            print("Saved override (\(mode)\(minutes.map { " for \(Int($0))m" } ?? "")) to \(store.overrideURL.path)")
        }

    case "resume":
        try store.saveOverride(nil, notify: true)
        if let reply = VaneIPCClient.send(.resume, socketURL: store.socketURL) {
            if reply.hasPrefix("ERR") {
                throw CLIError(description: "Vane.app failed to resume schedule: \(reply)")
            }
            print("Resumed smart schedule on Vane.app: \(reply)")
        } else {
            let hw = SMCHardwareProvider()
            let snap = hw.sampleSnapshot()
            var cfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
            cfg.enabled = true
            cfg.controlMode = .smartSchedule
            try store.saveConfig(cfg, notify: true)
            print("Cleared override and set controlMode=smart_schedule.")
        }

    case "auto":
        try store.saveOverride(OverrideState(mode: "auto", expiresAt: nil), notify: true)
        if let reply = VaneIPCClient.send(.setOverride(mode: "auto", minutes: nil), socketURL: store.socketURL) {
            if reply.hasPrefix("ERR") {
                throw CLIError(description: "Vane.app rejected auto mode: \(reply)")
            }
            print("Sent auto override to Vane.app: \(reply)")
        }
        let helperClient = HelperClient()
        let ok = helperClient.restoreAutomatic(fanIndex: nil)
        if !ok {
            let st = helperClient.ping()
            if st.reachable {
                throw CLIError(description: "Helper reachable but failed AUTO ALL (\(st.message))")
            }
            throw CLIError(description: "Helper unreachable at \(helperClient.socketPath); could not verify AUTO ALL")
        }
        print("Helper AUTO ALL: OK")

    case "schedule":
        let hw = SMCHardwareProvider()
        let snap = hw.sampleSnapshot()
        let cfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
        let validation = TopologyProfiles.validateSchedules(cfg.schedules)
        print("Control Mode: \(cfg.controlMode.rawValue)")
        print("Validation:   \(validation.summaryEN)")
        for r in cfg.schedules {
            print(String(
                format: "  %@ -> %@  [%-7s]  %@",
                formatMinute(r.startMinute),
                formatMinute(r.endMinute),
                (r.days.rawValue as NSString).utf8String ?? "",
                r.profileID
            ))
        }

    case "benchmark":
        let provider = SMCHardwareProvider()
        var samplesMS: [Double] = []
        var lastSnap: ThermalSnapshot?
        for _ in 0..<10 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            lastSnap = provider.sampleSnapshot()
            let t1 = DispatchTime.now().uptimeNanoseconds
            samplesMS.append(Double(t1 - t0) / 1_000_000.0)
        }
        let avgMS = samplesMS.reduce(0, +) / Double(max(1, samplesMS.count))
        let footprint = SMCHardwareProvider.currentProcessFootprint()

        print("=== Vane Benchmark ===")
        if let snap = lastSnap {
            print("Hardware:        \(snap.hardware.machineName) (\(snap.hardware.modelIdentifier)) · \(snap.hardware.chipName)")
            print("Sensors Read:    \(snap.sensors.count) keys, \(snap.fans.count) fan(s)")
        }
        print(String(format: "Sample Latency:  %.2f ms avg (10 iterations)", avgMS))
        print(String(format: "vanectl Memory:  RSS %.2f MB (%llu KB) · Phys %.2f MB (%llu KB)",
                     footprint.rssMB, footprint.rssKB, footprint.physFootprintMB, footprint.physFootprintKB))

        if let live = VaneIPCClient.fetchLiveStatus(socketURL: store.socketURL) {
            print(String(format: "Vane.app Live:   PID %d · RSS %.2f MB (%llu KB)", live.pid, Double(live.rssKB) / 1024.0, live.rssKB))
        } else {
            print("Vane.app Live:   not running")
        }

        let helperBin = "/Library/PrivilegedHelperTools/com.lilongsky.vane.smc-helper"
        if let attrs = try? FileManager.default.attributesOfItem(atPath: helperBin),
           let sz = attrs[.size] as? UInt64 {
            print(String(format: "Helper Binary:   %.1f KB (%llu bytes)", Double(sz) / 1024.0, sz))
        }

    case "export":
        var profileID: String?
        var asCode = false
        var outputPath: String?
        let rest = Array(args.dropFirst())
        var idx = 0
        while idx < rest.count {
            let tok = rest[idx]
            if tok == "--code" {
                asCode = true
                idx += 1
            } else if tok == "--profile" {
                guard idx + 1 < rest.count else {
                    throw CLIError(description: "Missing profile id after --profile")
                }
                profileID = rest[idx + 1]
                idx += 2
            } else if tok == "--output" || tok == "-o" {
                guard idx + 1 < rest.count else {
                    throw CLIError(description: "Missing file path after \(tok)")
                }
                outputPath = rest[idx + 1]
                idx += 2
            } else {
                throw CLIError(description: "Unknown option '\(tok)' for export")
            }
        }

        let hw = SMCHardwareProvider()
        let snap = hw.sampleSnapshot()
        let cfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
        let topo = cfg.topologyOverride ?? snap.hardware.detectedTopology

        let bundle: VaneShareBundle
        if let profileID {
            guard let target = cfg.profiles.first(where: { $0.id == profileID }) else {
                throw CLIError(description: "Profile '\(profileID)' not found.")
            }
            bundle = StrategyShareCodec.makeSingleProfileBundle(
                profile: target,
                hardware: snap.hardware,
                fans: snap.fans,
                topology: topo
            )
        } else {
            bundle = StrategyShareCodec.makeFullStrategyBundle(
                config: cfg,
                hardware: snap.hardware,
                fans: snap.fans
            )
        }

        let outputString: String
        if asCode {
            outputString = try StrategyShareCodec.encodeShareCode(bundle)
        } else {
            let jsonData = try StrategyShareCodec.encodeJSON(bundle)
            guard let s = String(data: jsonData, encoding: .utf8) else {
                throw CLIError(description: "Failed to encode UTF-8 JSON.")
            }
            outputString = s
        }

        if let outputPath {
            let url = URL(fileURLWithPath: outputPath)
            try outputString.write(to: url, atomically: true, encoding: .utf8)
            print("Exported \(bundle.kind.rawValue) to \(url.path)")
        } else {
            print(outputString)
        }

    case "import":
        var noAdapt = false
        var replace = false
        var sourceArg: String?
        for tok in args.dropFirst() {
            if tok == "--no-adapt" {
                noAdapt = true
            } else if tok == "--replace" {
                replace = true
            } else if tok == "-" || !tok.hasPrefix("-") {
                if sourceArg == nil {
                    sourceArg = tok
                } else {
                    throw CLIError(description: "Unexpected argument '\(tok)'")
                }
            } else {
                throw CLIError(description: "Unknown option '\(tok)' for import")
            }
        }
        guard let sourceArg else {
            throw CLIError(description: "Usage: vanectl import <file-or-code-or--> [--no-adapt] [--replace]")
        }

        let bundle: VaneShareBundle
        if sourceArg == "-" {
            let stdinData = FileHandle.standardInput.readDataToEndOfFile()
            bundle = try StrategyShareCodec.decode(data: stdinData)
        } else if sourceArg.lowercased().hasPrefix("vane1:") {
            bundle = try StrategyShareCodec.decode(sourceArg)
        } else {
            let fileURL = URL(fileURLWithPath: sourceArg)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                bundle = try StrategyShareCodec.decode(data: data)
            } else {
                bundle = try StrategyShareCodec.decode(sourceArg)
            }
        }

        let hw = SMCHardwareProvider()
        let snap = hw.sampleSnapshot()
        let currentCfg = store.loadConfig(fallbackHardware: snap.hardware, fans: snap.fans, saveIfMissing: false)
        let applied = try StrategyShareCodec.apply(
            bundle,
            to: currentCfg,
            targetHardware: snap.hardware,
            targetFans: snap.fans,
            adaptToHardware: !noAdapt,
            overwriteExistingProfile: replace
        )
        try store.saveConfig(applied.config, notify: true)
        let reloadReply = VaneIPCClient.send(.reloadConfig, socketURL: store.socketURL)
        let adaptLabel = applied.adaptedBounds ? "yes" : "no"
        let liveLabel = reloadReply ?? "saved offline (Vane.app not running)"
        print("Imported \(bundle.kind.rawValue): profiles=[\(applied.importedProfileIDs.joined(separator: ", "))], adaptedBounds=\(adaptLabel), daemon=\(liveLabel)")

    default:
        throw CLIError(description: "Unknown command '\(cmd)'. Run 'vanectl help' for usage.")
    }
}

do {
    try runCLI()
} catch {
    fputs("Error: \(error)\n", stderr)
    exit(1)
}
