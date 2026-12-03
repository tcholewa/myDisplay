// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "myDisplay",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MyDisplayCore",
            targets: ["MyDisplayCore"]
        ),
        .executable(
            name: "myDisplay",
            targets: ["myDisplay"]
        )
    ],
    targets: [
        .target(
            name: "CAppleSiliconDDC",
            path: "Sources/CAppleSiliconDDC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "MyDisplayCore",
            dependencies: ["CAppleSiliconDDC"],
            path: "Sources/MyDisplayCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "myDisplay",
            dependencies: ["MyDisplayCore"],
            path: "Sources/myDisplay",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .testTarget(
            name: "MyDisplayCoreTests",
            dependencies: ["MyDisplayCore"],
            path: "Tests/MyDisplayCoreTests"
        )
    ]
)
