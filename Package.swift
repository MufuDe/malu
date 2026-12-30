// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Malu",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MaluCore", targets: ["MaluCore"]),
        .executable(name: "malu", targets: ["malu"]),
        .executable(name: "MaluApp", targets: ["MaluApp"]),
    ],
    targets: [
        .target(name: "MaluCore"),
        .executableTarget(name: "malu", dependencies: ["MaluCore"]),
        .executableTarget(name: "MaluApp", dependencies: ["MaluCore"]),
    ]
)
