// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lexora",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Lexora", targets: ["Lexora"])
    ],
    targets: [
        .executableTarget(name: "Lexora", path: "Sources/Lexora")
    ]
)
