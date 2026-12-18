// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tally",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "TallyCore", targets: ["TallyCore"]),
        .executable(name: "tally-cli", targets: ["tally-cli"]),
        .executable(name: "Tally", targets: ["Tally"])
    ],
    targets: [
        .target(
            name: "TallyCore"
        ),
        .executableTarget(
            name: "tally-cli",
            dependencies: ["TallyCore"]
        ),
        .executableTarget(
            name: "Tally",
            dependencies: ["TallyCore"],
            linkerSettings: [
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "TallyCoreTests",
            dependencies: ["TallyCore"]
        ),
        .testTarget(
            name: "TallyAppTests",
            dependencies: ["Tally"]
        )
    ]
)
