// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XPinCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "XPinCore", type: .static, targets: ["XPinCore"])],
    targets: [
        .target(name: "XPinCore"),
        .testTarget(name: "XPinCoreTests", dependencies: ["XPinCore"])
    ]
)
