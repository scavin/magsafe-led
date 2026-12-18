// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "magsafe-led",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "LEDCore", targets: ["LEDCore"]),
        .library(name: "LEDProtocol", targets: ["LEDProtocol"]),
        .library(name: "LEDAPICore", targets: ["LEDAPICore"]),
        .library(name: "LEDMCPCore", targets: ["LEDMCPCore"]),
        .executable(name: "magsafe-led", targets: ["LEDCLI"]),
        .executable(name: "magsafe-led-helper", targets: ["LEDHelper"]),
        .executable(name: "magsafe-led-demo", targets: ["LEDDemo"]),
        .executable(name: "magsafe-led-api", targets: ["LEDAPI"]),
        .executable(name: "magsafe-led-mcp", targets: ["LEDMCP"])
    ],
    targets: [
        .target(
            name: "CSMCBridge",
            path: "Sources/CSMCBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "LEDCore",
            dependencies: ["CSMCBridge"],
            path: "Sources/LEDCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "LEDProtocol",
            dependencies: ["LEDCore"],
            path: "Sources/LEDProtocol"
        ),
        .target(
            name: "LEDHelperCore",
            dependencies: ["LEDCore", "LEDProtocol"],
            path: "Sources/LEDHelperCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "LEDAPICore",
            dependencies: ["LEDCore", "LEDProtocol"],
            path: "Sources/LEDAPICore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "LEDMCPCore",
            dependencies: ["LEDCore", "LEDProtocol"],
            path: "Sources/LEDMCPCore"
        ),
        .executableTarget(
            name: "LEDHelper",
            dependencies: ["LEDCore", "LEDProtocol", "LEDHelperCore"],
            path: "Sources/LEDHelper"
        ),
        .executableTarget(
            name: "LEDCLI",
            dependencies: ["LEDCore", "LEDProtocol", "LEDAPICore"],
            path: "Sources/LEDCLI"
        ),
        .executableTarget(
            name: "LEDDemo",
            dependencies: ["LEDCore", "LEDProtocol"],
            path: "Sources/LEDDemo",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "LEDAPI",
            dependencies: ["LEDProtocol", "LEDAPICore"],
            path: "Sources/LEDAPI"
        ),
        .executableTarget(
            name: "LEDMCP",
            dependencies: ["LEDProtocol", "LEDMCPCore"],
            path: "Sources/LEDMCP"
        ),
        .testTarget(
            name: "LEDCoreTests",
            dependencies: ["LEDCore"],
            path: "Tests/LEDCoreTests"
        ),
        .testTarget(
            name: "LEDProtocolTests",
            dependencies: ["LEDCore", "LEDProtocol"],
            path: "Tests/LEDProtocolTests"
        ),
        .testTarget(
            name: "SchedulerTests",
            dependencies: ["LEDCore", "LEDProtocol", "LEDHelperCore"],
            path: "Tests/SchedulerTests"
        ),
        .testTarget(
            name: "SecurityTests",
            dependencies: ["LEDCore", "LEDProtocol", "LEDHelperCore"],
            path: "Tests/SecurityTests"
        ),
        .testTarget(
            name: "LEDAPITests",
            dependencies: ["LEDCore", "LEDProtocol", "LEDHelperCore", "LEDAPICore"],
            path: "Tests/LEDAPITests"
        ),
        .testTarget(
            name: "LEDMCPTests",
            dependencies: ["LEDCore", "LEDProtocol", "LEDHelperCore", "LEDMCPCore"],
            path: "Tests/LEDMCPTests"
        )
    ]
)
