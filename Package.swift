// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AltSpaces",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Updates outside the Mac App Store: https://sparkle-project.org
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "AltSpaces",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/AltSpaces",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                // Sparkle.framework goes in Contents/Frameworks (scripts/bundle.sh).
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "AltSpacesTests", dependencies: ["AltSpaces"]),
    ]
)
