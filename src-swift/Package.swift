// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WorkbenchApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WorkbenchApp", targets: ["WorkbenchApp"])
    ],
    targets: [
        .executableTarget(name: "WorkbenchApp")
    ]
)
