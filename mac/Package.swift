// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Cruscotto",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Cruscotto", targets: ["Cruscotto"]),
    ],
    targets: [
        .executableTarget(
            name: "Cruscotto",
            path: "Sources/Cruscotto"
        ),
    ]
)
