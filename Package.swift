// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Overnight",
    platforms: [.macOS(.v12)],
    targets: [
        // What the agents run on each lifecycle event. C, so it starts in a
        // couple of milliseconds: an agent waits for it.
        .executableTarget(name: "overnight-hook", path: "Sources/hook"),
        // The only code that runs as root.
        .executableTarget(name: "overnight-helper", path: "Sources/helper",
                          linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // Everything that can be tested without a window. Foundation only.
        .target(name: "OvernightCore", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "overnight", dependencies: ["OvernightCore"], path: "Sources/Overnight",
                          linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("UserNotifications")]),
        .testTarget(name: "OvernightCoreTests", dependencies: ["OvernightCore"]),
    ]
)
