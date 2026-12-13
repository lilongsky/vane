#!/usr/bin/env swift
import Foundation

let args = CommandLine.arguments
let scriptURL = URL(fileURLWithPath: args[0]).standardizedFileURL
let rootURL = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let docsImagesURL = rootURL.appendingPathComponent("docs/images", isDirectory: true)

var copyDir: String?
if args.count >= 2 {
    copyDir = args[1]
}

func run(_ executable: String, _ arguments: [String], cwd: URL) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = arguments
    p.currentDirectoryURL = cwd
    try p.run()
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        throw NSError(domain: "render_screenshots", code: Int(p.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "Command failed: \(executable) \(arguments.joined(separator: " "))"
        ])
    }
}

try run("/usr/bin/swift", ["build", "-c", "release", "--product", "VaneApp"], cwd: rootURL)

let pipe = Pipe()
let showBin = Process()
showBin.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
showBin.arguments = ["build", "-c", "release", "--show-bin-path"]
showBin.currentDirectoryURL = rootURL
showBin.standardOutput = pipe
try showBin.run()
showBin.waitUntilExit()

let binPath = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
let vaneBin = URL(fileURLWithPath: binPath).appendingPathComponent("VaneApp").path

var renderArgs = ["--render-previews", docsImagesURL.path]
if let copyDir {
    renderArgs += ["--copy-dir", copyDir]
}

try run(vaneBin, renderArgs, cwd: rootURL)
print("Rendered 10 Retina PNG screenshots to \(docsImagesURL.path)")
