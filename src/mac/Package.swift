// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LightningText",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "LightningText", targets: ["LightningText"])
    ],
    targets: [
        .executableTarget(
            name: "LightningText",
            path: "sources/lightning_text",
            resources: [.copy("resources")]
        )
    ]
)
