// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "gainmap-hdr-tools",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "gainmap-hdr", targets: ["gainmap-hdr"])
    ],
    targets: [
        .executableTarget(name: "gainmap-hdr")
    ]
)
