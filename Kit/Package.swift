// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FluoresceinKit",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "FluoresceinKit", targets: ["FluoresceinKit"]),
    ],
    targets: [
        .target(
            name: "FluoresceinKit",
            swiftSettings: [
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ],
        ),
        .testTarget(name: "FluoresceinKitTests", dependencies: ["FluoresceinKit"]),
    ],
)
