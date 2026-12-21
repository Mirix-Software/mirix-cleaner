// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MirixCleaner",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MirixCleaner", targets: ["MirixCleaner"])
    ],
    targets: [
        .executableTarget(
            name: "MirixCleaner",
            path: "Sources/MirixCleaner",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("SceneKit"),
                .linkedFramework("CFNetwork"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration")
            ]
        )
    ]
)
