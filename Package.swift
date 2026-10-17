// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "NetX",
    platforms: [
        .iOS(.v13)
    ],
    products: [
        .library(
            name: "NetX",
            targets: ["NetX"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/airbnb/lottie-ios", from: "4.6.0")
    ],
    targets: [
        .target(
            name: "NetX",
            dependencies: [
                .product(name: "Lottie", package: "lottie-ios")
            ]
        ),
        .testTarget(
            name: "NetXTests",
            dependencies: ["NetX"],
            resources: [
                .process("Fixtures")
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
