// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AltSpaces",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "AltSpaces",
            path: "Sources/AltSpaces",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
    ]
)
