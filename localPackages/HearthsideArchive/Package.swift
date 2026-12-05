// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "HearthsideArchive",
    products: [
        .library(name: "HearthsideArchive", targets: ["HearthsideArchive"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")
    ],
    targets: [
        .target(
            name: "HearthsideArchive",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto")
            ],
            path: "Sources"
        ),
        .testTarget(
            name: "HearthsideArchiveTests",
            dependencies: ["HearthsideArchive"],
            path: "Tests"
        )
    ]
)
