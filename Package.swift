// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ArsoundCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "ArsoundCore", targets: ["ArsoundCore"])],
    targets: [
        .target(name: "ArsoundCore"),
        .testTarget(name: "ArsoundCoreTests", dependencies: ["ArsoundCore"])
    ]
)
