// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "lide",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "lide")],
    swiftLanguageModes: [.v5]
)
