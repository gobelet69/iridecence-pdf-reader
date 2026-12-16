// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Iridescence",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "IridescenceCore",
            targets: ["IridescenceCore"]
        ),
        .executable(
            name: "Iridescence",
            targets: ["IridescenceApp"]
        ),
        .executable(
            name: "IridescenceIndexer",
            targets: ["IridescenceIndexer"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ],
    targets: [
        .target(
            name: "IridescenceNativeCore",
            path: "Sources/IridescenceNativeCore",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-O3", "-mcpu=apple-m1", "-fno-math-errno"], .when(configuration: .release))
            ]
        ),
        .target(
            name: "IridescenceCore",
            dependencies: [
                "IridescenceNativeCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/IridescenceCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Vision"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit"),
                .linkedFramework("Metal"),
                .linkedFramework("CoreVideo")
            ]
        ),
        .executableTarget(
            name: "IridescenceApp",
            dependencies: ["IridescenceCore"],
            path: "Sources/IridescenceApp"
        ),
        .executableTarget(
            name: "IridescenceIndexer",
            dependencies: ["IridescenceNativeCore"],
            path: "Sources/IridescenceIndexer",
            linkerSettings: [
                .linkedFramework("PDFKit")
            ]
        ),
        .testTarget(
            name: "IridescenceTests",
            dependencies: ["IridescenceCore"],
            path: "Tests/IridescenceTests"
        )
    ]
)
