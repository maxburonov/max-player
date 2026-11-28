// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MaxPlayer",
    platforms: [.macOS(.v14)],
    dependencies: [
        // libmpv with FFmpeg, built for Apple platforms (LGPL build). Downloaded once at the first build.
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.0-n9.0.2"),
    ],
    targets: [
        .target(name: "MaxCore", path: "Sources/MaxCore"),
        .executableTarget(
            name: "MaxPlayer",
            dependencies: ["MaxCore", .product(name: "MPVKit", package: "MPVKit")],
            path: "Sources/MaxPlayer"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
