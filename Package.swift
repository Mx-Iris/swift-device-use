// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "swift-device-input",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DeviceInput", targets: ["DeviceInput"]),
        .executable(name: "device-input", targets: ["DeviceInputCommand"]),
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
            name: "DeviceInput",
            dependencies: [
                "CoreDevice",
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ]
        ),
        .executableTarget(
            name: "DeviceInputCommand",
            dependencies: [
                "DeviceInput",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // Shared test infrastructure. Not a product, so nothing outside this package can link it.
        .target(
            name: "TestingSupport",
            dependencies: ["DeviceInput"],
            path: "Tests/TestingSupport"
        ),
        .testTarget(
            name: "TestingSupportTests",
            dependencies: ["TestingSupport"]
        ),
        .testTarget(
            name: "DeviceInputTests",
            dependencies: ["DeviceInput", "TestingSupport"]
        ),
        .testTarget(
            name: "DeviceInputCommandTests",
            dependencies: ["DeviceInputCommand", "DeviceInput", "TestingSupport"]
        ),
    ]
)
