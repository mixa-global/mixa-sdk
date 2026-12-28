// swift-tools-version: 6.0
import PackageDescription

// Swift Package Manager only finds this file at the top of the repository. The code is in mixa-ios.
let package = Package(
    name: "MixaSDK",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "MixaSDK", targets: ["MixaSDK"])
    ],
    targets: [
        .target(
            name: "MixaSDK",
            path: "mixa-ios/Sources/MixaSDK",
            resources: [.copy("Resources/PrivacyInfo.xcprivacy")]
        ),
        .testTarget(name: "MixaSDKTests", dependencies: ["MixaSDK"], path: "mixa-ios/Tests/MixaSDKTests"),
    ]
)
