// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ExportCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ExportCore", targets: ["ExportCore"]),
    ],
    targets: [
        .target(name: "ExportCore"),
        .testTarget(name: "ExportCoreTests", dependencies: ["ExportCore"]),
    ]
)
