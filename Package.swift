// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CodexMonitorCore", targets: ["CodexMonitorCore"]),
        .executable(name: "CodexMonitor", targets: ["CodexMonitorApp"]),
        .executable(name: "CodexMonitorAudit", targets: ["CodexMonitorAudit"])
    ],
    targets: [
        .target(name: "CodexMonitorCore"),
        .executableTarget(
            name: "CodexMonitorApp",
            dependencies: ["CodexMonitorCore"],
            linkerSettings: [.linkedFramework("ServiceManagement")]
        ),
        .executableTarget(name: "CodexMonitorAudit", dependencies: ["CodexMonitorCore"]),
        .testTarget(name: "CodexMonitorCoreTests", dependencies: ["CodexMonitorCore"])
    ]
)
