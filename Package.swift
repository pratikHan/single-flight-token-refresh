// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Reauth",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
        .tvOS(.v15),
        .watchOS(.v8),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "Reauth", targets: ["Reauth"]),
        .library(name: "ReauthPKCE", targets: ["ReauthPKCE"]),
    ],
    targets: [
        .target(name: "Reauth"),
        .target(name: "ReauthPKCE", dependencies: ["Reauth"]),
        .testTarget(name: "ReauthTests", dependencies: ["Reauth"]),
        .testTarget(name: "ReauthPKCETests", dependencies: ["ReauthPKCE"]),
    ],
    swiftLanguageModes: [.v6]
)
