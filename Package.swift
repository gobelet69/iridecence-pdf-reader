// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Iridescence",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "IridescenceCore",
            targets: ["IridescenceCore"]
        ),
        .executable(
            name: "Iridescence",
            targets: ["IridescenceApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ],
    targets: [
        .target(
            name: "IridescenceCore",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/IridescenceCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Vision"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .executableTarget(
            name: "IridescenceApp",
            dependencies: ["IridescenceCore"],
            path: "Sources/IridescenceApp"
        ),
        .testTarget(
            name: "IridescenceTests",
            dependencies: ["IridescenceCore"],
            path: "Tests/IridescenceTests"
        )
    ]
)
