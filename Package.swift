// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MaxPlayer",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MaxCore", path: "Sources/MaxCore"),
        .executableTarget(name: "MaxPlayer", dependencies: ["MaxCore"], path: "Sources/MaxPlayer"),
    ],
    cxxLanguageStandard: .cxx17
)
