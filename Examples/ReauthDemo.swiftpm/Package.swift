// swift-tools-version: 6.0
// Open this folder in Xcode (or Swift Playgrounds) and run "Reauth Demo".
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "ReauthDemo",
    platforms: [.iOS("16.0")],
    products: [
        .iOSApplication(
            name: "Reauth Demo",
            targets: ["ReauthDemo"],
            bundleIdentifier: "com.example.reauth-demo",
            displayVersion: "0.1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .lightningBolt),
            accentColor: .presetColor(.indigo),
            supportedDeviceFamilies: [.pad, .phone],
            supportedInterfaceOrientations: [.portrait, .landscapeRight, .landscapeLeft, .portraitUpsideDown(.when(deviceFamilies: [.pad]))]
        )
    ],
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "ReauthDemo",
            dependencies: [.product(name: "Reauth", package: "single-flight-token-refresh")],
            path: "Sources"
        ),
    ]
)
