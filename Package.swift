// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Swoop",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Swoop", targets: ["Swoop"]),
        .executable(name: "ISSCli", targets: ["ISSCli"])
    ],
    targets: [
        .target(
            name: "ISS",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "Swoop",
            dependencies: ["ISS"]
        ),
        .executableTarget(
            name: "ISSCli",
            dependencies: ["ISS"],
            path: "Sources/ISSCli"
        ),
        .testTarget(
            name: "ISSTests",
            dependencies: ["ISS", "Swoop"]
        )
    ]
)
