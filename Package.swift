// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Vane",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "VaneCore", targets: ["VaneCore"]),
        .executable(name: "VaneApp", targets: ["VaneApp"]),
        .executable(name: "vanectl", targets: ["vanectl"])
    ],
    targets: [
        .target(
            name: "CSMCKit",
            path: "Sources/CSMCKit",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "VaneCore",
            dependencies: ["CSMCKit"],
            path: "Sources/VaneCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .executableTarget(
            name: "VaneApp",
            dependencies: ["VaneCore"],
            path: "Sources/VaneApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "vanectl",
            dependencies: ["VaneCore"],
            path: "Sources/VaneCLI"
        ),
        .testTarget(
            name: "VaneCoreTests",
            dependencies: ["VaneCore"],
            path: "Tests/VaneCoreTests"
        )
    ]
)
