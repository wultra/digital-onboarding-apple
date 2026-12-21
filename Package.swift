// swift-tools-version:6.2

import PackageDescription

let package = Package(
    name: "WultraDigitalOnboarding",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(name: "WultraDigitalOnboarding", targets: ["WultraDigitalOnboarding"])
    ],
    traits: [
        .trait(
            name: "ENABLE_ONBOARDING_DEMO",
            description: "Exposes demo-only getOTP endpoints for Wultra demo/mock servers. Do not enable in production."
        ),
        .trait(
            name: "ENABLE_LIVENESS_VERIFICATION",
            description: "Enables presence checks with iProov."
        )
    ],
    dependencies: [
        .package(url: "https://github.com/wultra/powerauth-mobile-sdk.git", .upToNextMajor(from: "2.1.0")),
        .package(url: "https://github.com/wultra/networking-apple.git", .upToNextMajor(from: "3.0.0")),
        .package(url: "https://github.com/iProov/ios.git", .upToNextMinor(from: "14.1.0"))
    ],
    targets: [
        .target(
            name: "WultraDigitalOnboarding",
            dependencies: [
                .product(name: "PowerAuth2", package: "powerauth-mobile-sdk"),
                .product(name: "WultraPowerAuthNetworking", package: "networking-apple"),
                .product(name: "iProov", package: "ios", condition: .when(traits: ["ENABLE_LIVENESS_VERIFICATION"]))
            ],
            path: "Sources"
        )
    ],
    swiftLanguageModes: [.v5]
)
