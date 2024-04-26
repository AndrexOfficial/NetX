// swift-tools-version: 5.7
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "NetX",
    platforms: [
        .iOS(.v13)
    ],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "NetX",
            targets: ["NetX"]),
    ],
    dependencies: [
        .package(url: "https://github.com/airbnb/lottie-ios", from: "4.4.0"),
        .package(url: "https://github.com/hyperoslo/Cache", from: "6.0.0"),
        .package(url: "https://github.com/Recouse/EventSource.git", from: "0.0.5")
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .target(
            name: "NetX",
            dependencies: [.product(name: "Lottie", package: "lottie-ios"),
                           .product(name: "EventSource", package: "EventSource")]),
        .testTarget(
            name: "NetXTests",
            dependencies: ["NetX",
                           .product(name: "Lottie", package: "lottie-ios"),
                           .product(name: "Cache", package: "Cache")])
    ],
    swiftLanguageVersions: [.v5]
)
