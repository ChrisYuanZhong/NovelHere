// swift-tools-version: 6.0
import PackageDescription

// Throwaway M0 spike (PLAN.md section 12, row "a"). Not part of the app.
let package = Package(
    name: "azure-measure",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "azure-measure", path: "Sources/azure-measure")
    ]
)
