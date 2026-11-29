// swift-tools-version: 6.0
import PackageDescription

// One target per module under Sources/<Target>, tests under Tests/<Target>Tests.
// Every test target bundles its Fixtures directory:
// Bundle.module.url(forResource: "Fixtures", withExtension: nil).
let modules = ["CoreModel", "TXTImport", "EPUBImport", "TTSConfig", "TTSControl", "TTSPlanning"]

func testTarget(for module: String) -> Target {
    .testTarget(
        name: "\(module)Tests",
        dependencies: module == "CoreModel" ? ["CoreModel"] : [.target(name: module), "CoreModel"],
        resources: [.copy("Fixtures")]
    )
}

let package = Package(
    name: "HereBookCore",
    platforms: [
        .iOS("27.0"),
        // Same OS generation as the iOS target, so `swift test` on the Mac sees the same APIs.
        .macOS("27.0"),
    ],
    products: modules.map { .library(name: $0, targets: [$0]) } + [
        .library(name: "HereBookCore", targets: modules),
    ],
    dependencies: [
        // MIT. Used by EPUBImport only.
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
    ],
    targets: [
        .target(name: "CoreModel"),
        .target(name: "TXTImport", dependencies: ["CoreModel"]),
        .target(
            name: "EPUBImport",
            dependencies: [
                "CoreModel",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ],
            // System libxml2 (`import libxml2`); the SDK ships its module map.
            linkerSettings: [.linkedLibrary("xml2")]
        ),
        .target(name: "TTSConfig", dependencies: ["CoreModel"]),
        .target(name: "TTSControl", dependencies: ["CoreModel"]),
        .target(name: "TTSPlanning", dependencies: ["CoreModel"]),
    ] + modules.map(testTarget(for:)) + [
        // Cross-module contracts: what one module hands to the next.
        .testTarget(name: "IntegrationTests", dependencies: modules.map { .target(name: $0) }),
    ]
)
