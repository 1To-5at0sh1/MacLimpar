// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacLimpar",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacLimpar", targets: ["MacLimparApp"])
    ],
    targets: [
        .target(
            name: "MacLimparCore",
            path: "Sources/MacLimparCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .target(
            name: "MoleBridge",
            dependencies: ["MacLimparCore"],
            path: "Sources/MoleBridge"
        ),
        .target(
            name: "DeepUninstaller",
            dependencies: ["MacLimparCore"],
            path: "Sources/DeepUninstaller"
        ),
        .target(
            name: "StartupManager",
            dependencies: ["MacLimparCore", "DeepUninstaller"],
            path: "Sources/StartupManager",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .target(
            name: "DedupEngine",
            dependencies: ["MacLimparCore"],
            path: "Sources/DedupEngine",
            linkerSettings: [
                .linkedLibrary("compression"),
                .linkedFramework("PDFKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CryptoKit")
            ]
        ),
        .target(
            name: "DocSnapshot",
            dependencies: ["MacLimparCore", "DedupEngine"],
            path: "Sources/DocSnapshot",
            linkerSettings: [
                .linkedLibrary("compression"),
                .linkedFramework("CoreServices")
            ]
        ),
        .target(
            name: "DiskAndSecurity",
            dependencies: ["MacLimparCore"],
            path: "Sources/DiskAndSecurity"
        ),
        .executableTarget(
            name: "MacLimparApp",
            dependencies: [
                "MacLimparCore",
                "MoleBridge",
                "DeepUninstaller",
                "StartupManager",
                "DedupEngine",
                "DocSnapshot",
                "DiskAndSecurity"
            ],
            path: "Sources/MacLimparApp",
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit")
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
