// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarginCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "MarginCore", targets: ["MarginCore"]),
        // The CloudKit adapter (ADR-014). Kept out of MarginCore so the core stays CloudKit-free.
        .library(name: "MarginCloud", targets: ["MarginCloud"]),
    ],
    targets: [
        .target(name: "MarginCore"),
        .target(name: "MarginCloud", dependencies: ["MarginCore"]),
        // Fixtures are read from the source tree (#filePath), so they are not bundled.
        .testTarget(name: "MarginCoreTests", dependencies: ["MarginCore"], exclude: ["Fixtures"]),
        .testTarget(name: "MarginCloudTests", dependencies: ["MarginCloud", "MarginCore"]),
    ]
)
