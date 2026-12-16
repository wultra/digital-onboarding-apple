# SDK Integration

## Requirements

- iOS 16.0+
- Xcode 26.0+ (Swift Package Manager integration uses [package traits](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md), and the package requires the Swift 6.2 toolchain)
- [PowerAuth Mobile SDK](https://github.com/wultra/powerauth-mobile-sdk) needs to be available in your project
- [Enrollment Onboarding Server](https://developers.wultra.com/components/enrollment-server/develop/documentation/onboarding/index)

## Swift Package Manager

Add `https://github.com/wultra/digital-onboarding-apple` repository as a package in Xcode UI and add `WultraDigitalOnboarding` library as a dependency.

Alternatively, you can add the dependency manually. For example:

```swift
// swift-tools-version:6.2
import PackageDescription
let package = Package(
    name: "YourLibrary",
    platforms: [
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "YourLibrary",
            targets: ["YourLibrary"]
        ),
    ],
    dependencies: [
        // Replace VERSION_DEFINITION with the actual package version.
        .package(url: "https://github.com/wultra/digital-onboarding-apple.git", from: "VERSION_DEFINITION")
    ],
    targets: [
        .target(
            name: "YourLibrary",
            dependencies: ["WultraDigitalOnboarding"]
        )
    ]
)
```

## CocoaPods

> CocoaPods integration is no longer available due to the fact that the project is in maintenance mode. Please migrate to Swift Package Manager.

## Demo endpoints (`getOTP`)

For testing against Wultra demo/mock servers, the SDK offers demo-only
`WDOActivationService.getOTP(...)` and `WDOVerificationService.getOTP(...)` methods that
retrieve the OTP directly, without waiting for an SMS or email. These are guarded by the
`ENABLE_ONBOARDING_DEMO` compilation flag and are **not** compiled in by default.

> ⚠️ Never enable this in a production application. The demo endpoints are only available on
> Wultra demo/mock deployments.

### Swift Package Manager

Compilation conditions never propagate from your app to a package's target, so the flag is exposed as a **package trait** named `ENABLE_ONBOARDING_DEMO`. Enable it
on the dependency (this works in any build configuration, not just `debug`):

```swift
dependencies: [
    .package(
        url: "https://github.com/wultra/digital-onboarding-apple.git",
        from: "VERSION_DEFINITION",
        traits: [.defaults, "ENABLE_ONBOARDING_DEMO"]
    )
]
```

If you add the SDK through the Xcode UI, enable the `ENABLE_ONBOARDING_DEMO` trait in the
package dependency's trait selection.

## Liveness verification (iProov)

The SDK can perform the presence check with [iProov](https://github.com/iProov/ios) for you. This is opt-in
and controlled by the `ENABLE_LIVENESS_VERIFICATION` package trait. When the trait is **disabled** (default),
the `iProov` package is not resolved or downloaded at all and `WDOVerificationService.presenceCheckInit` /
`presenceCheckSubmit` remain public, so you can integrate any presence-check provider yourself.

When the trait is **enabled**, `presenceCheckInit` and `presenceCheckSubmit` become internal and are replaced by
`WDOVerificationService.startPresenceCheck(from:configuration:progressCallback:)`. No iProov types are exposed by the SDK.

```swift
dependencies: [
    .package(
        url: "https://github.com/wultra/digital-onboarding-apple.git",
        from: "VERSION_DEFINITION",
        traits: [.defaults, "ENABLE_LIVENESS_VERIFICATION"]
    )
]
```

If you add the SDK through the Xcode UI, enable the `ENABLE_LIVENESS_VERIFICATION` trait in the package dependency's trait selection.
See [Presence check](Verifying-User.md#presence-check) for the usage.

## Async/Await

All asynchronous public APIs also provide `async throws` variants.

```swift
let configuration = try await configurationService.getConfiguration(processType: "onboarding")
let status = try await verificationService.status()
```

## Read next

- [Process Configuration](Process-Configuration.md)
