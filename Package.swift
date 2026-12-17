// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "swift-device-use",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DeviceUse", targets: ["DeviceUse"]),
        .executable(name: "device-use", targets: ["DeviceUseCommand"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(url: "https://github.com/Mx-Iris/FrameworkToolbox", from: "0.21.0"),
    ],
    targets: [
        // A stub of the private CoreDevice framework: a hand-written module interface plus a text-based
        // stub of its exports. The real framework is loaded at run time from the absolute install name
        // /Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/CoreDevice.
        .binaryTarget(
            name: "CoreDevice",
            path: "Frameworks/CoreDevice.xcframework"
        ),
        .target(
            name: "DeviceUse",
            dependencies: [
                "CoreDevice",
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ]
        ),
        .executableTarget(
            name: "DeviceUseCommand",
            dependencies: [
                "DeviceUse",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ]
        ),
        // Shared test infrastructure. Not a product, so nothing outside this package can link it.
        .target(
            name: "TestingSupport",
            dependencies: ["DeviceUse"],
            path: "Tests/TestingSupport"
        ),
        .testTarget(
            name: "TestingSupportTests",
            dependencies: ["TestingSupport"]
        ),
        .testTarget(
            name: "DeviceUseTests",
            dependencies: ["DeviceUse", "TestingSupport"]
        ),
        .testTarget(
            name: "DeviceUseCommandTests",
            dependencies: ["DeviceUseCommand", "DeviceUse", "TestingSupport"]
        ),
    ]
)
