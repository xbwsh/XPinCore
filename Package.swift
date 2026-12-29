// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XPinCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "XPinCore", type: .static, targets: ["XPinCore"])],
    targets: [
        .systemLibrary(name: "C200USB"),
        .target(name: "XPinCore", dependencies: ["C200USB"]),
        .testTarget(name: "XPinCoreTests", dependencies: ["XPinCore"])
    ]
)
