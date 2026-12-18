# SDK Integration

## Requirements

- iOS 16.0+
<<<<<<< HEAD
- Xcode 26.0+ (Swift Package Manager integration uses [package traits](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md), and the package requires the Swift 6.2 toolchain)
=======
- Swift tools 6.2+; Xcode 26.4+ for configuring [package traits](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0450-swiftpm-package-traits.md) in the Xcode UI
>>>>>>> 02f1870 (Initial implementation)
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

Enable the `ENABLE_LIVENESS_VERIFICATION` package trait to use
`WDOVerificationService.startPresenceCheck(from:configuration:progressCallback:)` for the integrated
[iProov](https://github.com/iProov/ios) presence check. No iProov types are exposed by the SDK.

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

<!-- begin box info -->
With the trait disabled (the default), SwiftPM does not resolve or download iProov.
`presenceCheckInit` and `presenceCheckSubmit` are available for legacy direct integrations.
<!-- end -->

## Integrated NFC Document Scanning (`ENABLE_NFC_SCANNING`)

The SDK provides an optional, opt-in NFC document scanning integration gated by the `ENABLE_NFC_SCANNING` Swift Package Manager trait. When this trait is disabled (default), the underlying scanning SDK is not linked into your application.

<!-- begin box warning -->
Integrated NFC document scanning is powered by **Signicat ReadID** (`readid.ui`), distributed via a private **AWS CodeArtifact** Swift package registry. Before enabling the `ENABLE_NFC_SCANNING` trait, you must obtain AWS credentials from Signicat and configure Swift Package Manager to access Signicat's registry. See [Signicat ReadID AWS CodeArtifact Setup](Signicat-ReadID-Setup.md).
<!-- end -->

### 1. Enable the `ENABLE_NFC_SCANNING` Trait

```swift
dependencies: [
    .package(
        url: "https://github.com/wultra/digital-onboarding-apple.git",
        from: "VERSION_DEFINITION",
        traits: [.defaults, "ENABLE_NFC_SCANNING"]
    )
]
```

In Xcode, enable `ENABLE_NFC_SCANNING` in the package dependency's trait settings. This exposes `startNFCScan` for the entire dependency graph. See [Scanning a document](Verifying-User.md#scanning-a-document).

### 2. Host App Entitlements and `Info.plist`

Add the **Near Field Communication Tag Reading** capability to your app target (`com.apple.developer.nfc.readersession.formats`):

```xml
<key>com.apple.developer.nfc.readersession.formats</key>
<array>
    <string>TAG</string>
    <string>PACE</string>
</array>
```

> Including `PACE` is required on iOS 16+ to read PACE-only EU national identity cards (for example French IDs issued from 2021 and Slovak IDs issued from 2022).

Add the following keys to your app's `Info.plist`:

```xml
<key>NFCReaderUsageDescription</key>
<string>Used to read the NFC chip in your identity document.</string>
<key>NSCameraUsageDescription</key>
<string>Used to scan the machine-readable zone on your identity document.</string>
<key>com.apple.developer.nfc.readersession.iso7816.select-identifiers</key>
<array>
    <string>A0000002471001</string>
    <string>A00000045645444C2D3031</string>
</array>
```

### 3. Styling, Orientation, and Privacy Manifest

- **UI styling and localization**: Pass a custom `WDONFCScanConfiguration` with `uiResources.customBundle` / `uiResources.customStringTableName`, or set dynamic colors (`uiResources.colors`), images (`uiResources.images`), fonts, and layout metrics directly.
- **Screen orientation**: Control orientation via `configuration.options.screenOrientation` (`.portraitOnly`, `.landscapeOnly`, `.allowAll`, `.inherit`).
- **Privacy manifest**: The underlying `ReadID_UI.xcframework` ships its own `PrivacyInfo.xcprivacy` manifest automatically.
>>>>>>> 02f1870 (Initial implementation)

## Async/Await

All asynchronous public APIs also provide `async throws` variants.

```swift
let configuration = try await configurationService.getConfiguration(processType: "onboarding")
let status = try await verificationService.status()
```

## Read next

- [Process Configuration](Process-Configuration.md)
