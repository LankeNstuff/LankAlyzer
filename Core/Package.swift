// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LankCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "LankCore", targets: ["LankCore"])],
    targets: [
        .target(name: "LankCore", resources: [.copy("Resources/oui.txt")]),
        .testTarget(name: "LankCoreTests", dependencies: ["LankCore"]),
    ]
)
